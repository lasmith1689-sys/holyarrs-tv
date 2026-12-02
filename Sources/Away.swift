import Foundation

/// Away from home (Release 5): when the PC's home address is silent, the same PC is tried by its Tailscale name
/// (Tailscale signed in on the PC and on this iPhone), and HolyArrs, the RTX server and Sportarr all follow.
/// Films and episodes then play as the PC's away stream (1080p, a few Mbps, straight from the file: /play?away=1)
/// instead of the 4K upscale, which cellular and a home upload can't carry. At home nothing changes.
///
/// 2026-12-02 (the app never reached the PC on cellular): plain HTTP to the ts.net name needs its own ATS exception
/// (project.yml), the PC's Tailscale address is tried beside the name in case the name doesn't resolve, and home and
/// Tailscale are asked at the same time, so being away costs at most the 3 s home wait.
@MainActor
final class Away: ObservableObject {
    static let shared = Away()
    static let defaultHost = "luke-primary-desktop.tail804d7f.ts.net"  // the PC on Luke's tailnet (MagicDNS, 2026-11-24)
    static let fallbackIP = "100.125.227.45"  // the same PC's Tailscale address (stable for the machine)

    /// The home address didn't answer and the Tailscale name did: every base below uses the Tailscale name.
    @Published private(set) var active = false
    @Published var host: String {
        didSet {
            UserDefaults.standard.set(host, forKey: "awayHost")
            reached = nil  // a host set by hand is tried first again
        }
    }
    /// The Tailscale host that answered last (the name, or the address when the name doesn't resolve).
    @Published private(set) var reached: String?
    private var checking: Task<Void, Never>?

    private init() {
        host = UserDefaults.standard.string(forKey: "awayHost") ?? Away.defaultHost
    }

    /// The host away requests go to.
    var effectiveHost: String { reached ?? host }

    /// The hosts to try away from home, in order. By default the PC's Tailscale address first, then its name:
    /// HolyArrs refuses sign-in and every change through a host name it hasn't been told about ("Saving is blocked
    /// because HolyArrs doesn't know the name ...", 2026-12-02) but takes the address. A host set by hand comes first.
    var candidates: [String] {
        var out: [String] = []
        let order = host.trimmingCharacters(in: .whitespacesAndNewlines) == Away.defaultHost
            ? [Away.fallbackIP, host] : [host, Away.fallbackIP]
        for h in order {
            let t = h.trimmingCharacters(in: .whitespacesAndNewlines)
            if !t.isEmpty, !out.contains(t) { out.append(t) }
        }
        return out
    }

    /// `url` with the Tailscale name in place of its host while away (same scheme, port and path).
    func route(_ url: URL?) -> URL? {
        guard let url, active else { return url }
        return Away.swap(url, host: effectiveHost)
    }

    nonisolated static func swap(_ url: URL, host: String) -> URL {
        let h = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !h.isEmpty, var c = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
        c.host = h
        return c.url ?? url
    }

    /// Home (3 s) and Tailscale (8 s) at the same time; home wins when it answers. One check at a time: callers join
    /// the one running.
    func check(home: URL?) async {
        if let checking { return await checking.value }
        let hosts = candidates
        let task = Task { @MainActor in
            defer { self.checking = nil }
            guard let home, Device.isTV == false else { self.active = false; return }
            async let away = Away.firstAnswering(home, hosts: hosts, timeout: 8)
            if await Away.answers(home, timeout: 3) {
                self.active = false
                return  // `away` is cancelled as the scope ends
            }
            if let h = await away {
                for c in hosts { Away.carryCookies(from: home, to: c) }  // the name or the address may answer next time
                self.reached = h
                self.active = true
            } else {
                self.active = false
            }
        }
        checking = task
        await task.value
    }

    /// HolyArrs' sign-in cookie belongs to the home address; the same PC by its Tailscale host gets a copy, so being
    /// away doesn't mean signing in again (Luke signs in with Plex, there is no saved password to fall back on).
    static func carryCookies(from home: URL, to host: String) {
        let store = HTTPCookieStorage.shared
        for c in store.cookies(for: home) ?? [] {  // the home copy is the current one: it replaces an older copy
            var p: [HTTPCookiePropertyKey: Any] = [.domain: host, .path: c.path, .name: c.name, .value: c.value]
            if let e = c.expiresDate { p[.expires] = e }
            if c.isSecure { p[.secure] = "TRUE" }
            if let copy = HTTPCookie(properties: p) { store.setCookie(copy) }
        }
    }

    /// The first of `hosts` at which `home`'s port answers, or nil.
    nonisolated static func firstAnswering(_ home: URL, hosts: [String], timeout: TimeInterval) async -> String? {
        guard !hosts.isEmpty else { return nil }
        return await withTaskGroup(of: (String, Bool).self) { group in
            for h in hosts {
                group.addTask { (h, await answers(swap(home, host: h), timeout: timeout)) }
            }
            // Results come back as (host, answered); the earliest host in order that answered wins as soon as every
            // host before it has failed, so a hanging name doesn't hold up an address that already answered.
            var done: [String: Bool] = [:]
            for await (h, ok) in group {
                done[h] = ok
                for c in hosts {
                    guard let r = done[c] else { break }  // still waiting on a host that comes first
                    if r { group.cancelAll(); return c }
                }
            }
            return nil
        }
    }

    nonisolated static func answers(_ base: URL, timeout: TimeInterval) async -> Bool {
        var req = URLRequest(url: base.appendingPathComponent("positions"))
        req.timeoutInterval = timeout
        req.cachePolicy = .reloadIgnoringLocalCacheData
        guard let (_, resp) = try? await URLSession.shared.data(for: req) else { return false }
        return (resp as? HTTPURLResponse)?.statusCode == 200
    }
}
