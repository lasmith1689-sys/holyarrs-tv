import Foundation
import Security

/// Keeps one HolyArrs sign-in per screen, whatever address the screen reaches HolyArrs at (2026-12-04: "it needs to
/// stop signing me out ... even if there's an update in the app").
///
/// HolyArrs hands out a new session cookie every hour (RotateEvery = 1 h) and the old one stops working a minute
/// later (rotateGrace). Cookies belong to one host, and Afterglow reaches the same HolyArrs at three: the home
/// address, the PC's Tailscale address and its Tailscale name. A cookie renewed on one host left the others with the
/// old one, and Away's copy from home could put that old one back over the new one: signed out within a minute.
/// So the cookie HolyArrs set last, on whichever host, is the one: it is saved in the keychain (an app update, a
/// restart or iOS clearing its cookies doesn't lose it) and given to every host. A session still ends after 7 days
/// unused or 30 days in all (HolyArrs' own limits); a saved password (Keychain) then signs in again by itself.
@MainActor
enum SessionKeep {
    static let prefix = "holyarrs_session"
    private static let service = "afterglow.holyarrs.session"

    struct Saved: Codable, Equatable {
        let name: String
        let value: String
        let path: String
        let expires: Date?
        var hosts: [String]
    }

    /// The hosts this HolyArrs answers at: its home address, then the PC's Tailscale address and name.
    static func hosts(home: URL?) -> [String] {
        var out: [String] = []
        if let h = home?.host { out.append(h) }
        for h in Away.shared.candidates where !out.contains(h) { out.append(h) }
        return out
    }

    static func cookie(on url: URL) -> HTTPCookie? {
        (HTTPCookieStorage.shared.cookies(for: url) ?? []).last { $0.name.hasPrefix(prefix) }
    }

    private static func saved(_ c: HTTPCookie, home: URL?) -> Saved {
        Saved(name: c.name, value: c.value, path: c.path.isEmpty ? "/" : c.path, expires: c.expiresDate, hosts: hosts(home: home))
    }

    /// After every answer from HolyArrs: the session cookie on the host it came from is the current one.
    static func adopt(from url: URL, home: URL?) {
        guard let c = cookie(on: url) else { return }
        let s = saved(c, home: home)
        if cached == nil { cached = load() }
        if cached == s { return }
        save(s)
        spread(s)
    }

    private static var cached: Saved?

    /// At launch and on going away or coming home. The cookie on the address about to be used wins (HolyArrs may
    /// have renewed it through a poster or video request, which don't pass through `adopt`); with none there (iOS
    /// cleared its cookies, or an app update), the one saved in the keychain. Either goes to every address.
    static func restore(home: URL?, current: URL?) {
        if let current, let c = cookie(on: current) {
            let s = saved(c, home: home)
            if cached == nil { cached = load() }
            if cached != s { save(s) }
            spread(s)
            return
        }
        guard var s = load() else { return }
        if let e = s.expires, e < Date() { clear(); return }
        for h in hosts(home: home) where !s.hosts.contains(h) { s.hosts.append(h) }
        spread(s)
    }

    static func spread(_ s: Saved) {
        let store = HTTPCookieStorage.shared
        for h in s.hosts {
            guard let u = URL(string: "http://\(h)/") else { continue }
            let mine = (store.cookies(for: u) ?? []).filter { $0.name.hasPrefix(prefix) }
            if mine.count == 1, mine[0].name == s.name, mine[0].value == s.value { continue }
            mine.forEach { store.deleteCookie($0) }  // an older key, or a second copy: only the current one stays
            var p: [HTTPCookiePropertyKey: Any] = [.domain: h, .path: s.path, .name: s.name, .value: s.value]
            if let e = s.expires { p[.expires] = e }
            if let c = HTTPCookie(properties: p) { store.setCookie(c) }
        }
    }

    /// Signing out: forgets the saved cookie and takes it off every host.
    static func forget(home: URL?) {
        let store = HTTPCookieStorage.shared
        var hs = hosts(home: home)
        for h in load()?.hosts ?? [] where !hs.contains(h) { hs.append(h) }
        for h in hs {
            guard let u = URL(string: "http://\(h)/") else { continue }
            (store.cookies(for: u) ?? []).filter { $0.name.hasPrefix(prefix) }.forEach { store.deleteCookie($0) }
        }
        clear()
    }

    // MARK: Keychain (this device only, readable after the first unlock so it works at launch in the background)

    static func load() -> Saved? {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return try? JSONDecoder().decode(Saved.self, from: d)
    }

    static func save(_ s: Saved) {
        guard let d = try? JSONEncoder().encode(s) else { return }
        clear()
        cached = s
        SecItemAdd([kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                    kSecAttrAccount as String: "session", kSecValueData as String: d,
                    kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly] as CFDictionary, nil)
    }

    static func clear() {
        cached = nil
        SecItemDelete([kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service] as CFDictionary)
    }
}
