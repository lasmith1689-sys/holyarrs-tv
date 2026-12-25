import Foundation

/// Finds the PC again when its home address changes. The router handed the PC a new address one night
/// (192.168.68.100 became .96 at 3:55 AM, Nov 26 2026) and every screen kept calling the old one. When the saved RTX
/// address doesn't answer (twice), this asks every address on this device's own network (its /24) at the same port
/// whether it is the RTX server (GET /whoami), all at once with a short timeout, and moves HolyArrs, the RTX server
/// and Sportarr (all on the PC) to the address that says it is. Only addresses that pointed at the old host change.
/// The rules are in PCAddress (tested in the logic check).
@MainActor
enum PCFinder {
    private static var running: Task<Bool, Never>?
    /// When each network (/24) other than the PC's was last looked over.
    private static var scanned: [String: Date] = [:]

    /// True when the PC was found at a new address (the addresses were updated).
    @discardableResult
    static func relocate(rtx: RTXServer, api: HolyArrs, sportarr: Sportarr) async -> Bool {
        if let running { return await running.value }
        let task = Task { @MainActor () -> Bool in
            defer { running = nil }
            // Only a saved private IP address can go stale this way (not a name, not this machine in the screen check).
            guard let home = rtx.homeBase, let oldHost = home.host, PCAddress.isPrivate(oldHost),
                  let saved = PCAddress.prefix(of: oldHost) else { return false }
            // On cellular (no Wi-Fi or Ethernet address) there is no home network to look over: go straight to the
            // away check instead of waiting on the home address and the PC's local name (2026-12-02).
            guard let local = localPrefix() else { return false }
            // Another network than the PC's, and the PC answers through Tailscale: go on with that at once, and look
            // over this network behind the app. Searching first (3 + 4 + 6 s and 253 addresses) held the sign-in back
            // on every fresh start in another house: 45 s of spinner (Florida, 2026-12-25).
            if local != saved {
                await Away.shared.check(home: home)
                if Away.shared.active {
                    if behind == nil, PCAddress.shouldScan(local: local, saved: saved, lastScan: scanned[local]) {
                        behind = Task { @MainActor in
                            defer { behind = nil }
                            if let found = await search(home: home, oldHost: oldHost, saved: saved) {
                                move(rtx: rtx, api: api, sportarr: sportarr, from: oldHost, to: found)
                            }
                        }
                    }
                    return false
                }
            }
            guard let found = await search(home: home, oldHost: oldHost, saved: saved) else { return false }
            move(rtx: rtx, api: api, sportarr: sportarr, from: oldHost, to: found)
            return true
        }
        running = task
        return await task.value
    }

    /// The search that goes on behind the app while the PC is reached through Tailscale.
    private static var behind: Task<Void, Never>?

    /// The PC's new address on this device's network, or nil when it still answers at the saved one or isn't here.
    private static func search(home: URL, oldHost: String, saved: String) async -> String? {
        if await Away.answers(home, timeout: 3) { return nil }
        let port = home.port ?? 8787
        // By name first: the PC announces afterglow-pc.local (2026-11-28), so no sweep is needed.
        if let found = await byName(port: port), found != oldHost { return found }
        guard let local = localPrefix(),
              PCAddress.shouldScan(local: local, saved: saved, lastScan: scanned[local]) else { return nil }
        // A second, longer look before sweeping 253 addresses: a PC that is busy or waking answers late.
        if await Away.answers(home, timeout: 6) { return nil }
        if local != saved { scanned[local] = Date() }
        return await scan(prefix: local, port: port, skip: oldHost)
    }

    private static func move(rtx: RTXServer, api: HolyArrs, sportarr: Sportarr, from oldHost: String, to found: String) {
        rtx.address = PCAddress.moved(rtx.address, from: oldHost, to: found)
        api.address = PCAddress.moved(api.address, from: oldHost, to: found)
        sportarr.address = PCAddress.moved(sportarr.address, from: oldHost, to: found)
    }

    /// The PC by its announced name: it must answer /whoami as the RTX server, then its private IPv4 address is kept
    /// (the saved addresses stay numbers; a name lookup on every request would be slower).
    nonisolated static func byName(port: Int) async -> String? {
        guard let url = URL(string: "http://\(PCAddress.mdnsName):\(port)"), await isRTX(url, timeout: 4) else { return nil }
        return await Task.detached { resolveIPv4(PCAddress.mdnsName) }.value
    }

    nonisolated static func resolveIPv4(_ host: String) -> String? {
        var hints = addrinfo()
        hints.ai_family = AF_INET
        hints.ai_socktype = SOCK_STREAM
        var res: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, nil, &hints, &res) == 0, let first = res else { return nil }
        defer { freeaddrinfo(res) }
        for p in sequence(first: first, next: { $0.pointee.ai_next }) {
            guard let sa = p.pointee.ai_addr else { continue }
            var buf = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(sa, p.pointee.ai_addrlen, &buf, socklen_t(buf.count), nil, 0, NI_NUMERICHOST) == 0 {
                let ip = String(cString: buf)
                if PCAddress.isPrivate(ip) { return ip }
            }
        }
        return nil
    }

    /// The first three parts of this device's private IPv4 address ("192.168.68"), from Wi-Fi or Ethernet (never
    /// cellular).
    nonisolated static func localPrefix() -> String? {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return nil }
        defer { freeifaddrs(list) }
        for p in sequence(first: first, next: { $0.pointee.ifa_next }) {
            guard let sa = p.pointee.ifa_addr, sa.pointee.sa_family == UInt8(AF_INET) else { continue }
            let name = String(cString: p.pointee.ifa_name)
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(sa, socklen_t(sa.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0
            else { continue }
            let ip = String(cString: host)
            guard PCAddress.isPrivate(ip), let prefix = PCAddress.prefix(of: ip) else { continue }
            if name.hasPrefix("en") { return prefix }  // Wi-Fi or Ethernet only
        }
        return nil
    }

    /// Every address on the /24 at once (1.5 s each); the first that says it is the RTX server wins.
    nonisolated static func scan(prefix: String, port: Int, skip: String) async -> String? {
        await withTaskGroup(of: String?.self) { group in
            for n in 1...254 {
                let ip = "\(prefix).\(n)"
                if ip == skip { continue }
                group.addTask {
                    guard let url = URL(string: "http://\(ip):\(port)") else { return nil }
                    return await isRTX(url, timeout: 1.5) ? ip : nil
                }
            }
            for await ip in group {
                if let ip {
                    group.cancelAll()
                    return ip
                }
            }
            return nil
        }
    }

    /// The host at `base` answers GET /whoami as the RTX server.
    nonisolated static func isRTX(_ base: URL, timeout: TimeInterval) async -> Bool {
        var req = URLRequest(url: base.appendingPathComponent("whoami"))
        req.timeoutInterval = timeout
        req.cachePolicy = .reloadIgnoringLocalCacheData
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200 else { return false }
        return PCAddress.isRTX(data)
    }
}
