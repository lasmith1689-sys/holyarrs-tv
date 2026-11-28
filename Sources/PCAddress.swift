import Foundation

/// The PC finder's rules (no network, no UI), so the logic check on the Mac tests them:
///   swiftc Sources/JSON.swift ... Sources/PCAddress.swift ci/logic/main.swift
/// Audit 2026-11-28: the finder took the first host on the /24 that answered GET /positions (any device could), and
/// swept every network the iPhone joined (a hotel's too) each minute HolyArrs was unreachable. Now a host must say
/// it is the RTX server (GET /whoami), and a network other than the PC's is looked over at most every 30 minutes.
enum PCAddress {
    /// What GET /whoami answers on the RTX server (rtx-upscale-stream src/server.py, 2026-11-28).
    static let service = "rtx-upscale-stream"
    /// The name the PC announces on the house network (rtx-upscale-stream src/announce.py, mDNS / Bonjour).
    static let mdnsName = "afterglow-pc.local"
    /// A network other than the PC's (another house, a hotel) is looked over at most this often.
    static let foreignScanGap: TimeInterval = 30 * 60

    /// `address` with `to` as its host when its host is `from`; otherwise unchanged.
    static func moved(_ address: String, from: String, to: String) -> String {
        let t = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var c = URLComponents(string: t), c.host == from else { return address }
        c.host = to
        return c.string ?? address
    }

    /// A private IPv4 address (10/8, 172.16/12, 192.168/16). Tailscale (100.64/10) and names are not.
    static func isPrivate(_ ip: String) -> Bool {
        let p = ip.split(separator: ".").compactMap { Int($0) }
        guard p.count == 4, p.allSatisfy({ (0...255).contains($0) }) else { return false }
        return p[0] == 10 || (p[0] == 192 && p[1] == 168) || (p[0] == 172 && (16...31).contains(p[1]))
    }

    /// "192.168.68" for "192.168.68.96"; nil for anything that isn't an IPv4 address.
    static func prefix(of ip: String) -> String? {
        let p = ip.split(separator: ".", omittingEmptySubsequences: false)
        guard p.count == 4, p.allSatisfy({ Int($0).map { (0...255).contains($0) } ?? false }) else { return nil }
        return p.prefix(3).joined(separator: ".")
    }

    /// The body of GET /whoami from the RTX server, and nothing else.
    static func isRTX(_ data: Data) -> Bool {
        guard let j = try? JSON.parse(data) else { return false }
        return j["service"].string == service
    }

    /// Whether to look over this device's network (`local`, its /24) for the PC: always when it is the PC's saved
    /// network; another network at most once every `foreignScanGap`.
    static func shouldScan(local: String, saved: String, lastScan: Date?, now: Date = Date()) -> Bool {
        if local == saved { return true }
        guard let lastScan else { return true }
        return now.timeIntervalSince(lastScan) > foreignScanGap
    }
}
