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
/// unused or 30 days in all (HolyArrs' own limits, signin.go): a Plex sign-in is then needed again; only a sign-in
/// with a name and password (Keychain, "Stay signed in") signs in again by itself.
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
    static func adopt(from url: URL, home: URL?, force: Bool = false) {
        guard let c = cookie(on: url) else { return }
        let s = saved(c, home: home)
        if cached == nil { cached = load() }
        if cached == s, !force { return }
        save(s)
        spread(s)
    }

    private static var cached: Saved?

    /// Every different session key this screen holds, to try in turn at launch (HolyArrs.restore): the one on the
    /// address about to be used, the keychain's, then each other address's. Which is newest can't be told from the
    /// cookies (a renewal keeps the expiry; a poster or video request can renew one address outside `adopt`; iOS may
    /// not have written the newest cookie to disk before the app was closed), so HolyArrs is asked. A retired key is
    /// simply refused (signin.go: no family revocation), so a wrong try costs one request.
    static func options(home: URL?, current: URL?) -> [Saved] {
        var out: [Saved] = []
        func add(_ s: Saved) { if !out.contains(where: { $0.value == s.value }) { out.append(s) } }
        if let current, let c = cookie(on: current) { add(saved(c, home: home)) }
        if var k = load(), k.expires.map({ $0 > Date() }) ?? true {
            for h in hosts(home: home) where !k.hosts.contains(h) { k.hosts.append(h) }
            add(k)
        }
        for h in hosts(home: home) {
            if let u = URL(string: "http://\(h)/"), let c = cookie(on: u) { add(saved(c, home: home)) }
        }
        return out
    }

    /// Makes `s` the key: saved, and on every address.
    static func use(_ s: Saved) {
        if cached == nil { cached = load() }
        if cached != s { save(s) }
        spread(s)
    }

    /// Going away or coming home: the saved key on every address that has none yet. An address that has a key keeps
    /// it (it may be newer: a poster or video request can renew it); `options` settles any doubt at the next refusal.
    static func spreadSaved(home: URL?) {
        guard let s = load() else { return }
        for h in hosts(home: home) {
            guard let u = URL(string: "http://\(h)/"), cookie(on: u) == nil else { continue }
            put(s, on: u)
        }
    }

    /// `s` on one address only, replacing whatever key it had there (a try, before HolyArrs has taken it).
    static func put(_ s: Saved, on url: URL) {
        guard let h = url.host else { return }
        let store = HTTPCookieStorage.shared
        (store.cookies(for: url) ?? []).filter { $0.name.hasPrefix(prefix) }.forEach { store.deleteCookie($0) }
        var p: [HTTPCookiePropertyKey: Any] = [.domain: h, .path: s.path, .name: s.name, .value: s.value]
        if let e = s.expires { p[.expires] = e }
        if let c = HTTPCookie(properties: p) { store.setCookie(c) }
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
