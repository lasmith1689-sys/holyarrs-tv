// Casting away from home (Sources/CastRelay.swift), run on the Mac in the screen check against ci/relay/upstream.py:
//   swiftc -o relay Sources/CastRelay.swift ci/relay/main.swift && ./relay http://127.0.0.1:8801
import Foundation

final class Tally: @unchecked Sendable { var failures = 0 }
let tally = Tally()
func check(_ ok: Bool, _ what: String) {
    print((ok ? "CHECK passed: " : "CHECK FAILED: ") + what)
    if !ok { tally.failures += 1 }
}

func get(_ url: URL, _ headers: [String: String] = [:], method: String = "GET", on http: URLSession) async -> (Int, Data, HTTPURLResponse?) {
    var r = URLRequest(url: url, timeoutInterval: 15)
    r.httpMethod = method
    for (k, v) in headers { r.setValue(v, forHTTPHeaderField: k) }
    guard let (d, a) = try? await http.data(for: r), let h = a as? HTTPURLResponse else { return (0, Data(), nil) }
    return (h.statusCode, d, h)
}

func run(_ pc: String) async {
    let relay = CastRelay()
    let http = URLSession(configuration: .ephemeral)
    let playlist = URL(string: pc + "/tvs/a/index.m3u8?t=2.1&live=1")!
    let local = await relay.address(for: playlist, host: "127.0.0.1")
    check(local != playlist && local.path.hasSuffix("/tvs/a/index.m3u8") && local.query == "t=2.1&live=1",
          "the stream gets an address on this device: path and query kept")
    let direct = await get(playlist, on: http)
    let through = await get(local, on: http)
    check(through.0 == 200 && through.1 == direct.1 && !through.1.isEmpty, "playlist byte for byte")
    check(through.2?.value(forHTTPHeaderField: "Content-Type") == "application/vnd.apple.mpegurl", "and its type")

    func beside(_ name: String) -> URL { URL(string: name, relativeTo: local)!.absoluteURL }  // as a player resolves a segment
    let big = beside("big.ts")
    let wanted = await get(URL(string: pc + "/tvs/a/big.ts")!, on: http).1
    let whole = await get(big, on: http)
    check(whole.0 == 200 && whole.1 == wanted && wanted.count > 10_000_000, "a 10 MB segment, byte for byte")
    let part = await get(big, ["Range": "bytes=1000-70999"], on: http)
    check(part.0 == 206 && part.1 == Data(wanted[1000..<71000])
          && part.2?.value(forHTTPHeaderField: "Content-Range") == "bytes 1000-70999/\(wanted.count)", "a byte range")
    let head = await get(big, method: "HEAD", on: http)
    check(head.0 == 200 && head.1.isEmpty && head.2?.value(forHTTPHeaderField: "Content-Length") == "\(wanted.count)", "HEAD: the size, no body")
    let again = await get(big, ["Range": "bytes=0-9"], on: http)
    check(again.1 == Data(wanted[0..<10]), "the connection still works after HEAD")

    let same = await withTaskGroup(of: Bool.self) { g in
        for _ in 0..<8 { g.addTask { await get(big, on: http).1 == wanted } }
        var ok = true
        for await x in g { ok = ok && x }
        return ok
    }
    check(same, "8 segments at once")

    let agent = await get(beside("agent.ts"), ["User-Agent": "AppleCoreMedia/1.0 (Apple TV)"], on: http)
    check(String(decoding: agent.1, as: UTF8.self) == "AppleCoreMedia/1.0 (Apple TV)", "the PC sees which device asked")

    let t0 = Date()
    var n = 0, first = 9.0
    if let (bytes, _) = try? await http.bytes(from: beside("slow.ts")) {
        do {
            for try await _ in bytes {
                n += 1
                if n == 50_000 { first = Date().timeIntervalSince(t0) }
            }
        } catch {}
    }
    check(n == 200_000 && first < 1.5, "handed on as it arrives, not held until the end (first part after \(String(format: "%.2f", first)) s)")

    let cut = await get(beside("cut.ts"), on: http)
    check(cut.0 == 0 || cut.1.count < 200_000, "the PC gone half way is an error, not a short segment passed off as whole")
    let missing = await get(beside("none.ts"), on: http)
    check(missing.0 == 404, "missing on the PC: 404")
    let root = "http://127.0.0.1:\(local.port ?? 0)"
    let del = await get(URL(string: "\(root)/\(relay.word)/rec/delete?id=r1")!, on: http)
    check(del.0 == 404 && !String(decoding: del.1, as: UTF8.self).contains("DELETED"), "only playlists and media: the PC's other pages can't be reached")
    let stranger = await get(URL(string: "\(root)/tvs/a/big.ts")!, on: http)
    let guess = await get(URL(string: "\(root)/0123/tvs/a/big.ts")!, on: http)
    check(stranger.0 == 404 && guess.0 == 404, "without this launch's word: 404")
    check(CastRelay.upstream("/w/tvs/../rec/x.ts", word: "w", origin: URL(string: pc)!) == nil, "no climbing out of a folder")

    relay.stop()  // as after iOS put the app to sleep
    try? await Task.sleep(nanoseconds: 300_000_000)
    let fresh = await relay.address(for: playlist, host: "127.0.0.1")
    let revived = await get(fresh, on: http)
    check(fresh != playlist && revived.1 == direct.1, "a server that was taken away is started again")
    let none = await relay.address(for: playlist, host: nil)
    check(none == playlist, "no Wi-Fi: the PC's own address")
    let https = URL(string: "https://example.com/a.m3u8")!
    let left = await relay.address(for: https, host: "127.0.0.1")
    check(left == https, "an https address is left alone")
}

let done = DispatchSemaphore(value: 0)
let pc = CommandLine.arguments[1]
Task.detached {
    await run(pc)
    done.signal()
}
if done.wait(timeout: .now() + 120) == .timedOut { check(false, "finished within 2 minutes") }
print(tally.failures == 0 ? "relay: all passed" : "relay: \(tally.failures) FAILED")
exit(tally.failures == 0 ? 0 : 1)
