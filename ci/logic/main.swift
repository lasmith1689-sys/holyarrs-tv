// Merge rules for Continue Watching (Sources/Resume.swift), run on the Mac in the screen check:
//   swiftc -o logic Sources/JSON.swift Sources/Resume.swift Sources/Recovery.swift Sources/PCAddress.swift Sources/DownloadQueue.swift Sources/EpisodeOrder.swift ci/logic/main.swift && ./logic
// Each case is one device's view: its own notes (UserDefaults) and what GET /positions answered.
import Foundation

var failures = 0
func check(_ ok: Bool, _ what: String) {
    print((ok ? "CHECK passed: " : "CHECK FAILED: ") + what)
    if !ok { failures += 1 }
}

func fresh() {
    Resume.store = UserDefaults(suiteName: "afterglow-logic-\(UUID().uuidString)")!
}

func entry(_ t: Double, _ d: Double, _ at: Double, _ place: String = "iphone") -> JSON {
    .object(["t": .number(t), "duration": .number(d), "at": .number(at), "where": .string(place)])
}

let now = Date().timeIntervalSince1970

// 1. The bug from 2026-11-23: this device mirrored The Matrix earlier; the iPhone then removed it, so the PC has no
//    position, only a tombstone. Before the fix this device sent it straight back.
fresh()
_ = Resume.merge(.object(["matrix": entry(3120, 8160, now - 3600)]))
var r = Resume.merge(.object([:]), cleared: .object(["matrix": .number(now - 60)]))
check(r.positions["matrix"] == nil && r.push.isEmpty, "a title cleared on another screen stays cleared here (no re-send)")
check(Resume.position("matrix") == nil && Resume.local()["matrix"] == nil, "and this device forgets its own copy")

// 2. Progress made here while the PC was away, newer than anything the PC holds: it goes up, with its time.
fresh()
Resume.save("dune", 2500, duration: 9300)
let savedAt = Resume.savedAt("dune") ?? 0
r = Resume.merge(.object(["dune": entry(1000, 9300, now - 7200, "apple-tv")]))
check(r.positions["dune"]?.t == 2500 && r.push == [Resume.Push(id: "dune", t: 2500, d: 9300, at: savedAt)],
      "offline progress newer than the PC's is sent up with the time it was saved")

// 3. The PC's note is newer: it wins, nothing is sent.
fresh()
Resume.save("heat", 1200, duration: 10200)
r = Resume.merge(.object(["heat": entry(5400, 10200, now + 30, "apple-tv")]))
check(r.positions["heat"]?.t == 5400 && r.push.isEmpty, "a newer position from another screen replaces this one")
check(r.positions["heat"]?.place == "apple-tv", "and keeps where it was watched")

// 4. Finished here (or removed here) after the PC's note: the clear goes up, with its time.
fresh()
Resume.save("alien", 3000, duration: 7000)
Resume.clear("alien")
let clearedAt = Resume.savedAt("alien") ?? 0
r = Resume.merge(.object(["alien": entry(3000, 7000, now - 600)]))
check(r.positions["alien"] == nil && r.push == [Resume.Push(id: "alien", t: 0, d: 7000, at: clearedAt)],
      "a clear made here reaches the PC with its time")

// 5. Watched again here after another screen cleared it: this device's newer save wins and goes up.
fresh()
Resume.save("jaws", 900, duration: 7440)
r = Resume.merge(.object([:]), cleared: .object(["jaws": .number(now - 3600)]))
check(r.positions["jaws"]?.t == 900 && r.push.count == 1, "watching again after a clear elsewhere brings it back")

// 6. An older PC that sends no "cleared": behaves as before (offline progress still goes up).
fresh()
Resume.save("big", 700, duration: 6200)
r = Resume.merge(.object([:]))
check(r.positions["big"]?.t == 700 && r.push.count == 1, "with an older PC, progress it lacks is still sent")

// 7. On Demand entries are not this list's, and the local copy (Continue Watching before the PC answers) matches.
fresh()
r = Resume.merge(.object(["od:movie-1": entry(600, 5400, now), "matrix": entry(3120, 8160, now)]))
check(r.positions["od:movie-1"] == nil, "On Demand positions stay out of the films' list")
check(Resume.local() == r.positions, "the copy kept here is the merged list")

// 8. Release 3 recovery: three tries (3, 10, 20 s), then Try again; a long healthy run starts the count over.
var rec = Recovery()
check(rec.next() == 3 && rec.next() == 10 && rec.next() == 20 && rec.next() == nil && rec.tries == 3,
      "a dropped stream is rebuilt three times, then the viewer gets Try again")
rec.reset()
check(rec.next() == 3, "Try again (or a healthy minute of playing) starts the tries over")
let t0 = Date()
check(!Recovery.stalled(since: nil, now: t0) && !Recovery.stalled(since: t0.addingTimeInterval(-10), now: t0)
      && Recovery.stalled(since: t0.addingTimeInterval(-16), now: t0), "buffering over 15 s counts as a drop, 10 s does not")
check(Recovery.lost(at: 4323, attempt: 2) == "Lost the PC at 1:12:03. Trying again (2 of 3)", "the drop message names the time")
check(Recovery.busy(title: "Dune", place: "iphone", taken: false) == "The PC is upscaling Dune for the iPhone."
      && Recovery.busy(title: "Heat", place: "apple-tv", taken: true) == "The PC switched to Heat for the Apple TV."
      && Recovery.busy(title: "", place: "", taken: false) == "The PC is upscaling another film for another screen.",
      "a busy PC says which film and which screen")

// 9. Audit 2026-11-28: a failure only teaches something about this screen when the stream never played here.
check(Recovery.afterFailure(neverPlayed: false, hdrFilm: true, failedStarts: 0) == (false, false),
      "a Wi-Fi drop mid-film on an HDR screen keeps HDR and 4K (plain retry)")
check(Recovery.afterFailure(neverPlayed: true, hdrFilm: true, failedStarts: 1) == (true, false),
      "an HDR film that never started retries as SDR")
check(Recovery.afterFailure(neverPlayed: true, hdrFilm: false, failedStarts: 1) == (false, false)
      && Recovery.afterFailure(neverPlayed: true, hdrFilm: false, failedStarts: 2) == (false, true),
      "one failed start retries the 4K stream; a second goes to 1080p")
check(!Recovery.startTimedOut(since: nil, now: t0) && !Recovery.startTimedOut(since: t0.addingTimeInterval(-30), now: t0)
      && Recovery.startTimedOut(since: t0.addingTimeInterval(-41), now: t0),
      "a stream stuck at 0:00 for over 40 s is rebuilt (no error needed)")

// 10. The PC finder (audit 2026-11-28): only a host that says it is the RTX server, and only nearby networks.
check(PCAddress.moved("http://192.168.68.100:8787", from: "192.168.68.100", to: "192.168.68.96") == "http://192.168.68.96:8787"
      && PCAddress.moved("http://192.168.68.100:6262/", from: "192.168.68.100", to: "192.168.68.96") == "http://192.168.68.96:6262/",
      "the PC's addresses move to the new host, port and path kept")
check(PCAddress.moved("http://luke-primary-desktop.tail804d7f.ts.net:8787", from: "192.168.68.100", to: "192.168.68.96")
      == "http://luke-primary-desktop.tail804d7f.ts.net:8787"
      && PCAddress.moved("http://192.168.68.50:9898", from: "192.168.68.100", to: "192.168.68.96") == "http://192.168.68.50:9898",
      "an address on another host (Tailscale, another machine) is left alone")
check(PCAddress.isPrivate("192.168.68.96") && PCAddress.isPrivate("10.0.0.4") && PCAddress.isPrivate("172.20.1.9")
      && !PCAddress.isPrivate("100.125.227.45") && !PCAddress.isPrivate("127.0.0.1") && !PCAddress.isPrivate("8.8.8.8")
      && !PCAddress.isPrivate("192.168.68") && !PCAddress.isPrivate("192.168.68.300") && !PCAddress.isPrivate("luke-pc"),
      "only private IPv4 addresses count as a home address (not Tailscale, loopback or names)")
check(PCAddress.prefix(of: "192.168.68.96") == "192.168.68" && PCAddress.prefix(of: "192.168.68.") == nil
      && PCAddress.prefix(of: "1.2.3.4.5") == nil, "the /24 of an address")
check(PCAddress.isRTX(Data(#"{"service": "rtx-upscale-stream", "version": 1, "host": "LUKE"}"#.utf8))
      && !PCAddress.isRTX(Data(#"{"positions": {}, "cleared": {}}"#.utf8)) && !PCAddress.isRTX(Data("<html>".utf8)),
      "only the RTX server's /whoami counts (any device answering /positions did before)")
check(PCAddress.shouldScan(local: "192.168.68", saved: "192.168.68", lastScan: t0, now: t0)
      && PCAddress.shouldScan(local: "10.1.2", saved: "192.168.68", lastScan: nil, now: t0)
      && !PCAddress.shouldScan(local: "10.1.2", saved: "192.168.68", lastScan: t0.addingTimeInterval(-600), now: t0)
      && PCAddress.shouldScan(local: "10.1.2", saved: "192.168.68", lastScan: t0.addingTimeInterval(-1900), now: t0),
      "the PC's own network is always looked over; another (a hotel) at most every 30 minutes")

// 11. Downloads: one active job, the rest queued, even between jobs (audit 2026-11-28).
typealias Job = DownloadQueue.Job
check(DownloadQueue.queued([Job(downloading: true, progress: 0.4, eta: 300), Job(downloading: true, progress: 0, eta: 900),
                            Job(downloading: true, progress: 0, eta: 600)]) == [1, 2], "behind a job part way in, the rest wait")
check(DownloadQueue.queued([Job(downloading: true, progress: 0, eta: 900), Job(downloading: true, progress: 0, eta: 600),
                            Job(downloading: false, progress: 0, eta: nil)]) == [0],
      "between jobs (none started) the soonest done is active and the others still show Queued")
check(DownloadQueue.queued([Job(downloading: true, progress: 0, eta: nil)]).isEmpty
      && DownloadQueue.queued([Job(downloading: true, progress: 0, eta: nil), Job(downloading: true, progress: 0, eta: nil)]) == [1],
      "a lone job is never queued; with no times, the first listed is active")

// 12. Up next and phone copies rolling forward (Sources/EpisodeOrder.swift, 2026-11-29).
let s5 = (1...8).map { (id: "e\($0)", season: 5, episode: $0) }
check(EpisodeOrder.next(after: "e4", in: s5) == 4, "after S5 E4 comes S5 E5")
check(EpisodeOrder.next(after: "e8", in: s5) == nil, "after the last episode the PC has: nothing")
check(EpisodeOrder.next(after: "e2", in: [(id: "e2", season: 5, episode: 2), (id: "e4", season: 5, episode: 4)]) == nil,
      "a missing episode is never skipped (S5 E3 not on the PC: no Up next after S5 E2)")
check(EpisodeOrder.next(after: "s1e10", in: [(id: "s1e10", season: 1, episode: 10), (id: "s2e1", season: 2, episode: 1)]) == 1,
      "the last episode of a season leads to episode 1 of the next")
check(EpisodeOrder.next(after: "x", in: s5) == nil, "an id not in the list: nothing")
let keepDay = EpisodeOrder.keepFor, w0 = Date(timeIntervalSince1970: 1_800_000_000)
check(!EpisodeOrder.expired(finishedAt: w0, keep: nil, now: w0.addingTimeInterval(keepDay - 60)), "watched 23:59 ago: still on the iPhone")
check(EpisodeOrder.expired(finishedAt: w0, keep: nil, now: w0.addingTimeInterval(keepDay)), "watched a day ago: leaves the iPhone")
check(!EpisodeOrder.expired(finishedAt: w0, keep: true, now: w0.addingTimeInterval(keepDay * 10)), "kept: never leaves by itself")
check(!EpisodeOrder.expired(finishedAt: nil, keep: nil, now: w0), "not finished: never leaves by itself")

Resume.save("moved", 601, duration: 7200)
Resume.reconcile(previous: ["moved": "m:moon|2009"], current: ["one": "m:moon|2009", "two": "m:moon|2009"])
check(Resume.position("moved") == 601, "ambiguous file replacement stays local")
Resume.reconcile(previous: ["moved": "m:moon|2009"], current: ["one": "m:moon|2009"])
check(Resume.position("one") == 601 && Resume.position("moved") == nil, "unique replacement keeps the position")
var clockSample = MediaClock()
check(!clockSample.stalled(0, playing: true, now: w0), "fresh item")
check(clockSample.stalled(0, playing: true, now: w0.addingTimeInterval(16)), "playing but clock frozen")
check(!clockSample.stalled(0, playing: false, now: w0.addingTimeInterval(120)), "pause resets watchdog")
check(!clockSample.stalled(1, playing: true, now: w0.addingTimeInterval(200)), "resume after long pause")

print(failures == 0 ? "All logic checks passed." : "\(failures) logic check(s) failed.")
exit(failures == 0 ? 0 : 1)
