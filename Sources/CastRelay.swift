#if !os(tvOS)
import Foundation
import Network

/// Casting away from home (Luke, 2026-12-24, in Florida: he plays on the iPhone, then casts to an Apple TV in the
/// house, and neither The Gilded Age nor the Bears game would play). With AirPlay the Apple TV fetches the stream's
/// address itself, and an Apple TV that isn't on Tailscale can't reach the PC. So away from home the player is given
/// an address on this iPhone instead: a small HTTP server on the house Wi-Fi that hands on each playlist and segment
/// from the PC as it arrives. The Apple TV only ever talks to the iPhone; nothing is installed on it.
///
/// * Used from the start of playback, not when casting begins: AirPlay takes over the address already playing.
/// * It answers only addresses starting with a random word made at each launch, and only for playlists and media
///   files, so nobody else on that Wi-Fi can use it to reach the PC's other pages.
/// * No Wi-Fi, or the server doesn't answer its own check: the PC's address is used as before.
/// No UI and no AVFoundation here, so the Mac check (ci/relay) runs this same file against a local server.
final class CastRelay: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    static let shared = CastRelay()
    static let kinds: Set<String> = ["m3u8", "ts", "m4s", "mp4", "aac", "vtt"]

    let word = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
    /// Everything below is touched only on this queue.
    private let queue = DispatchQueue(label: "afterglow.cast-relay")
    private var listener: NWListener?
    private var origin: URL?
    private var clients: [ObjectIdentifier: Client] = [:]
    private var jobs: [Int: Client] = [:]
    private lazy var session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.urlCache = nil
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        c.timeoutIntervalForRequest = 30
        c.httpMaximumConnectionsPerHost = 6
        let q = OperationQueue()
        q.underlyingQueue = queue
        q.maxConcurrentOperationCount = 1
        return URLSession(configuration: c, delegate: self, delegateQueue: q)
    }()

    /// The start's one answer (used on `queue` only).
    private final class Once: @unchecked Sendable {
        private var done: CheckedContinuation<UInt16?, Never>?
        init(_ d: CheckedContinuation<UInt16?, Never>) { done = d }
        func give(_ port: UInt16?) { done?.resume(returning: port); done = nil }
    }

    /// One connection from the Apple TV (or this iPhone's own player).
    private final class Client: @unchecked Sendable {
        let connection: NWConnection
        var buffer = Data()
        var task: URLSessionDataTask?
        var answered = false
        var last = false  // close after this answer
        init(_ c: NWConnection) { connection = c }
    }

    /// `stream` (on the PC) as an address on this iPhone that a TV on the same Wi-Fi can open, or `stream` itself when
    /// that can't be had.
    func address(for stream: URL, host: String? = CastRelay.wifiAddress()) async -> URL {
        guard let host, stream.scheme == "http", var root = URLComponents(url: stream, resolvingAgainstBaseURL: true) else { return stream }
        let target = root.percentEncodedPath + (root.percentEncodedQuery.map { "?" + $0 } ?? "")
        root.percentEncodedPath = ""
        root.percentEncodedQuery = nil
        root.fragment = nil
        guard let from = root.url else { return stream }
        for fresh in [false, true] {  // iOS takes a sleeping app's server away without saying: check it, else a new one
            guard let port = await start(from: from, fresh: fresh) else { continue }
            let base = "http://\(host):\(port)/\(word)"
            if await CastRelay.alive(base + "/ping") { return URL(string: base + target) ?? stream }
        }
        return stream
    }

    func stop() {
        queue.async {
            self.listener?.cancel()
            self.listener = nil
            for c in self.clients.values { self.drop(c) }
        }
    }

    private static func alive(_ address: String) async -> Bool {
        guard let u = URL(string: address) else { return false }
        var r = URLRequest(url: u, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 2)
        r.setValue("close", forHTTPHeaderField: "Connection")
        let s = URLSession(configuration: .ephemeral)
        defer { s.finishTasksAndInvalidate() }
        guard let (_, a) = try? await s.data(for: r) else { return false }
        return (a as? HTTPURLResponse)?.statusCode == 200
    }

    /// The server's port, started if it isn't running. nil: it didn't start within 3 s.
    private func start(from: URL, fresh: Bool) async -> UInt16? {
        await withCheckedContinuation { (done: CheckedContinuation<UInt16?, Never>) in
            queue.async {
                self.origin = from
                if !fresh, let p = self.listener?.port?.rawValue, p != 0 { done.resume(returning: p); return }
                self.listener?.cancel()
                self.listener = nil
                guard let l = try? NWListener(using: .tcp) else { done.resume(returning: nil); return }
                self.listener = l
                let answer = Once(done)
                l.newConnectionHandler = { [weak self] c in self?.accept(c) }
                l.stateUpdateHandler = { [weak self, weak l] state in
                    switch state {
                    case .ready: answer.give(l?.port?.rawValue)
                    case .failed, .cancelled:
                        if let self, let l, self.listener === l { self.listener = nil }
                        answer.give(nil)
                    default: break
                    }
                }
                l.start(queue: self.queue)
                self.queue.asyncAfter(deadline: .now() + 3) { answer.give(nil) }
            }
        }
    }

    // MARK: one request after another on a connection

    private func accept(_ connection: NWConnection) {
        let c = Client(connection)
        clients[ObjectIdentifier(c)] = c
        connection.stateUpdateHandler = { [weak self, weak c] state in
            guard let self, let c else { return }
            switch state {
            case .failed, .cancelled: self.drop(c)
            default: break
            }
        }
        connection.start(queue: queue)
        read(c)
    }

    private func drop(_ c: Client) {
        guard clients.removeValue(forKey: ObjectIdentifier(c)) != nil else { return }
        if let t = c.task { jobs[t.taskIdentifier] = nil; t.cancel() }
        c.task = nil
        c.connection.stateUpdateHandler = nil
        c.connection.cancel()
    }

    private func read(_ c: Client) {
        c.connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self, weak c] data, _, ended, error in
            guard let self, let c else { return }
            if let data { c.buffer.append(data) }
            if error != nil || ended || c.buffer.count > 65536 { self.drop(c); return }
            if c.task == nil { self.next(c) }
            if self.clients[ObjectIdentifier(c)] != nil { self.read(c) }
        }
    }

    /// Takes the next whole request out of the buffer, if there is one.
    private func next(_ c: Client) {
        guard let end = c.buffer.range(of: Data("\r\n\r\n".utf8)) else { return }
        let head = String(decoding: c.buffer[c.buffer.startIndex..<end.lowerBound], as: UTF8.self)
        c.buffer = Data(c.buffer[end.upperBound...])
        guard let r = CastRelay.parse(head) else { c.last = true; reply(c, 400); return }
        c.last = r.close
        if r.target == "/\(word)/ping" { reply(c, 200, body: r.method == "HEAD" ? "" : "ok"); return }
        guard r.method == "GET" || r.method == "HEAD" else { reply(c, 405); return }
        guard let origin, let u = CastRelay.upstream(r.target, word: word, origin: origin) else { reply(c, 404); return }
        var q = URLRequest(url: u)
        q.httpMethod = r.method
        q.setValue("identity", forHTTPHeaderField: "Accept-Encoding")  // passed on byte for byte
        q.setValue("1", forHTTPHeaderField: "X-Afterglow-Relay")
        if let range = r.range { q.setValue(range, forHTTPHeaderField: "Range") }
        if let agent = r.agent { q.setValue(agent, forHTTPHeaderField: "User-Agent") }  // the PC's log shows the TV
        let t = session.dataTask(with: q)
        c.task = t
        c.answered = false
        jobs[t.taskIdentifier] = c
        t.resume()
    }

    struct Request: Equatable {
        var method = "", target = "", range: String?, agent: String?, close = false
    }

    static func parse(_ head: String) -> Request? {
        let lines = head.components(separatedBy: "\r\n")
        let first = (lines.first ?? "").split(separator: " ")
        guard first.count == 3, first[1].hasPrefix("/"), first[2].hasPrefix("HTTP/1.") else { return nil }
        var r = Request(method: String(first[0]), target: String(first[1]), close: first[2] == "HTTP/1.0")
        for l in lines.dropFirst() {
            guard let i = l.firstIndex(of: ":") else { continue }
            let v = l[l.index(after: i)...].trimmingCharacters(in: .whitespaces)
            switch l[..<i].lowercased() {
            case "range": r.range = v
            case "user-agent": r.agent = v
            case "connection": if v.lowercased() == "close" { r.close = true }
            default: break
            }
        }
        return r
    }

    /// The PC's address for what was asked of this iPhone: only below the word, only playlists and media files.
    static func upstream(_ target: String, word: String, origin: URL) -> URL? {
        guard target.hasPrefix("/\(word)/"), var out = URLComponents(url: origin, resolvingAgainstBaseURL: false) else { return nil }
        let rest = target.dropFirst(word.count + 1)
        guard let asked = URLComponents(string: "http://x" + String(rest)), !asked.path.contains(".."),
              kinds.contains((asked.path as NSString).pathExtension.lowercased()) else { return nil }
        out.percentEncodedPath = asked.percentEncodedPath
        out.percentEncodedQuery = asked.percentEncodedQuery
        return out.url
    }

    private func reply(_ c: Client, _ code: Int, body: String = "") {
        let head = "HTTP/1.1 \(code) \(CastRelay.reason(code))\r\nContent-Length: \(body.utf8.count)\r\n"
            + "Connection: \(c.last ? "close" : "keep-alive")\r\n\r\n"
        c.connection.send(content: Data((head + body).utf8), completion: .contentProcessed { _ in })
        finished(c)
    }

    /// The answer has gone out: close, or take the request that may already be waiting.
    private func finished(_ c: Client) {
        c.task = nil
        if c.last {
            c.connection.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { [weak self, weak c] _ in
                if let c { self?.drop(c) }
            })
        } else if !c.buffer.isEmpty {
            next(c)
        }
    }

    static func reason(_ code: Int) -> String {
        [200: "OK", 206: "Partial Content", 400: "Bad Request", 404: "Not Found", 405: "Method Not Allowed",
         416: "Range Not Satisfiable", 502: "Bad Gateway"][code] ?? "Status"
    }

    // MARK: the PC's answer, handed on as it arrives

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard let c = jobs[dataTask.taskIdentifier], let a = response as? HTTPURLResponse else { completionHandler(.cancel); return }
        var head = "HTTP/1.1 \(a.statusCode) \(CastRelay.reason(a.statusCode))\r\n"
        for h in ["Content-Type", "Content-Length", "Content-Range", "Accept-Ranges", "Cache-Control"] {
            if let v = a.value(forHTTPHeaderField: h) { head += "\(h): \(v)\r\n" }
        }
        if a.value(forHTTPHeaderField: "Content-Length") == nil { c.last = true }  // its end is the connection's end
        head += "Connection: \(c.last ? "close" : "keep-alive")\r\n\r\n"
        c.answered = true
        c.connection.send(content: Data(head.utf8), completion: .contentProcessed { _ in })
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        jobs[dataTask.taskIdentifier]?.connection.send(content: data, completion: .contentProcessed { _ in })
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let c = jobs.removeValue(forKey: task.taskIdentifier) else { return }
        if error == nil { finished(c); return }
        c.task = nil
        if c.answered { drop(c) } else { reply(c, 502) }  // cut short: closing tells the player to ask again
    }

    /// This iPhone's address on the Wi-Fi (en0), or nil without Wi-Fi.
    static func wifiAddress() -> String? {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return nil }
        defer { freeifaddrs(list) }
        var p = list
        while let i = p {
            defer { p = i.pointee.ifa_next }
            guard let a = i.pointee.ifa_addr, a.pointee.sa_family == UInt8(AF_INET), String(cString: i.pointee.ifa_name) == "en0",
                  i.pointee.ifa_flags & UInt32(IFF_UP) != 0 else { continue }
            var name = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(a, socklen_t(a.pointee.sa_len), &name, socklen_t(name.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let ip = String(cString: name)
            if !ip.hasPrefix("169.254.") { return ip }
        }
        return nil
    }
}
#endif
