import Foundation

/// Release 3: a film or episode that drops comes back by itself, and every failure says what happened.
/// The rules and the words live here (no UI, no AVFoundation) so the logic check on the Mac tests them:
///   swiftc Sources/JSON.swift Sources/Resume.swift Sources/Recovery.swift ci/logic/main.swift
struct Recovery {
    /// Waits before each try to rebuild the stream: three tries over about half a minute, then Try again or Back.
    static let delays: [Double] = [3, 10, 20]
    /// Buffering this long while the viewer wants it to play counts as a drop.
    static let stallLimit: Double = 15
    /// A slow start says so after this long (the PC upscales the first minutes before it answers).
    static let slowStart: Double = 20
    /// Playing this long without trouble starts the try count over.
    static let healthy: Double = 60
    /// A stream the player has had this long without starting never will (the basement Apple TV sat at 0:00 with no
    /// error on Nov 26): it is rebuilt. The PC answers /play only once the first segments exist, so a healthy start
    /// takes a few seconds.
    static let neverStarted: Double = 40

    private(set) var tries = 0

    /// The player got the stream at `since` and it hasn't played yet: long enough to give up on it.
    static func startTimedOut(since: Date?, now: Date = Date()) -> Bool {
        guard let since else { return false }
        return now.timeIntervalSince(since) > neverStarted
    }

    /// What a failure says about this screen (audit 2026-11-28). Only a stream that never played here does: an HDR
    /// film that never started goes to the SDR stream, and any film that failed to start twice goes to the 1080p
    /// stream. A drop after it played (Wi-Fi, the PC busy) is a plain retry and changes neither.
    /// `failedStarts` counts this failure.
    static func afterFailure(neverPlayed: Bool, hdrFilm: Bool, failedStarts: Int) -> (sdr: Bool, small: Bool) {
        guard neverPlayed else { return (false, false) }
        return (hdrFilm, failedStarts >= 2)
    }

    /// The wait before the next try, or nil when the tries are used up.
    mutating func next() -> Double? {
        guard tries < Recovery.delays.count else { return nil }
        defer { tries += 1 }
        return Recovery.delays[tries]
    }

    mutating func reset() { tries = 0 }

    static var limit: Int { delays.count }

    /// Buffering since `since` (nil: not buffering) has gone on long enough to rebuild the stream.
    static func stalled(since: Date?, now: Date = Date()) -> Bool {
        guard let since else { return false }
        return now.timeIntervalSince(since) > stallLimit
    }

    /// "the Apple TV", "the iPhone", or "another screen" (the PC's name for the screen, from /play's where=).
    static func screen(_ place: String) -> String {
        switch place.lowercased() {
        case "apple-tv", "appletv", "apple tv": return "the Apple TV"
        case "iphone": return "the iPhone"
        case "ipad": return "the iPad"
        case "web", "tablet": return "the tablet"
        case "pc": return "the PC"
        default: return "another screen"
        }
    }

    static func lost(at seconds: Double, attempt: Int) -> String {
        "Lost the PC at \(Resume.label(seconds)). Trying again (\(attempt) of \(limit))"
    }

    static func gaveUp(at seconds: Double) -> String {
        "Lost the PC at \(Resume.label(seconds)). It didn't come back after \(limit) tries."
    }

    /// Another screen has the PC's one 4K film: before starting (busy) or after it took this one (taken).
    static func busy(title: String, place: String, taken: Bool) -> String {
        let who = title.isEmpty ? "another film" : title
        return taken ? "The PC switched to \(who) for \(screen(place))." : "The PC is upscaling \(who) for \(screen(place))."
    }

    static let busyNote = "It upscales one 4K film at a time. Playing here stops it there."
    static let slowLine = "Still starting. The PC is upscaling the first minutes, which can take up to 4 minutes."
}

/// TimeControlStatus can stay playing on a frozen item. Measure its clock independently.
struct MediaClock {
    private var last: Double?
    private var since: Date?
    mutating func stalled(_ seconds: Double, playing: Bool, now: Date = Date()) -> Bool {
        guard playing, seconds.isFinite else { last = nil; since = nil; return false }
        defer { last = seconds }
        if last != seconds { since = now; return false }
        return Recovery.stalled(since: since, now: now)
    }
}
