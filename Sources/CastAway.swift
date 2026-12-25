import SwiftUI

/// Casting away from home: the player gets this iPhone's own address for the stream (CastRelay.swift), so an Apple TV
/// in the house can fetch it through the iPhone. At home, and on the Apple TV, nothing changes.
extension Away {
    /// Where to play `url` from. `-castRelay loopback` (the screen check) uses the relay at home too.
    func playable(_ url: URL) async -> URL {
        #if os(iOS)
        if UserDefaults.standard.string(forKey: "castRelay") == "loopback" {
            return await CastRelay.shared.address(for: url, host: "127.0.0.1")
        }
        return active ? await CastRelay.shared.address(for: url) : url
        #else
        return url
        #endif
    }

    /// While this iPhone hands a stream on to a TV its screen doesn't lock by itself: the TV gets the picture
    /// through it.
    func keepAwake(casting: Bool) {
        #if os(iOS)
        let on = casting && active
        if UIApplication.shared.isIdleTimerDisabled != on { UIApplication.shared.isIdleTimerDisabled = on }
        #endif
    }
}

#if os(iOS)
import AVFoundation

/// A cast that goes on when the phone is used for something else (Luke, 2026-12-25: The Gilded Age played on the Apple
/// TV through the phone, and stopped when he left Afterglow). The PC's log showed the phone taking the picture back as
/// he left, two minutes further on, then pausing. So while a TV has the picture:
/// * the player is told to go on in the background (audiovisualBackgroundPlaybackPolicy; its default pauses video);
/// * a pause iOS makes because the app left the screen is undone while the sound still goes to the TV;
/// * if the TV does lose it, the phone goes back to where the TV was, not to the newest part of the stream.
/// On the phone's own screen nothing changes: leaving the app pauses, as before.
/// Each step is noted in the PC's request log (GET /note, which answers 404 and does nothing else).
@MainActor
final class CastKeeper {
    private weak var player: AVPlayer?
    private let base: () -> URL?
    private let returns: Bool  // go back to the TV's spot (not for a live channel)
    private var external: NSKeyValueObservation?
    private var watching: [NSObjectProtocol] = []
    private var grace: UIBackgroundTaskIdentifier = .invalid
    private(set) var casting = false
    private var endedAt: Date?
    private var spot: Double?
    private var looks = 0  // looks left at where the phone went on after a cast
    private var undone = 0
    private var leftAt: Date?
    private var notedAt = Date.distantPast

    /// The screen check has no AirPlay: `-castKeep test` counts every playback as a cast, and `plain` does so without
    /// asking for it to go on (what happened before).
    static var pretend: Bool { ["test", "plain"].contains(UserDefaults.standard.string(forKey: "castKeep") ?? "") }
    private static var plain: Bool { UserDefaults.standard.string(forKey: "castKeep") == "plain" }

    init(_ player: AVPlayer, returns: Bool, base: @escaping () -> URL?) {
        self.player = player
        self.returns = returns
        self.base = base
        external = player.observe(\.isExternalPlaybackActive, options: [.initial, .new]) { [weak self] _, _ in
            Task { @MainActor in self?.changed() }
        }
        on(AVPlayer.rateDidChangeNotification, player) { [weak self] n in
            let why = n.userInfo?[AVPlayer.rateDidChangeReasonKey] as? AVPlayer.RateDidChangeReason
            Task { @MainActor in self?.rateChanged(why) }
        }
        on(UIApplication.didEnterBackgroundNotification, nil) { [weak self] _ in Task { @MainActor in self?.left() } }
        on(UIApplication.willEnterForegroundNotification, nil) { [weak self] _ in Task { @MainActor in self?.back() } }
        on(AVAudioSession.interruptionNotification, nil) { [weak self] n in
            let type = (n.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt).flatMap(AVAudioSession.InterruptionType.init)
            let resume = (n.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt)
                .map { AVAudioSession.InterruptionOptions(rawValue: $0).contains(.shouldResume) } ?? false
            Task { @MainActor in self?.interrupted(began: type == .began, resume: resume) }
        }
    }

    private func on(_ name: Notification.Name, _ object: AnyObject?, _ run: @escaping @Sendable (Notification) -> Void) {
        watching.append(NotificationCenter.default.addObserver(forName: name, object: object, queue: .main, using: run))
    }

    func stop() {
        external = nil
        for w in watching { NotificationCenter.default.removeObserver(w) }
        watching = []
        endGrace()
        player = nil
    }

    private func changed() {
        guard let p = player else { return }
        let now = p.isExternalPlaybackActive || CastKeeper.pretend
        guard now != casting else { return }
        casting = now
        p.audiovisualBackgroundPlaybackPolicy = now && !CastKeeper.plain ? .continuesIfPossible : .automatic
        if now { endedAt = nil; looks = 0 } else { endedAt = Date(); looks = 5 }
        note(now ? "tv-on" : "tv-off")
    }

    /// The sound still goes to the TV.
    private var toTV: Bool {
        CastKeeper.pretend || AVAudioSession.sharedInstance().currentRoute.outputs.contains { $0.portType == .airPlay }
    }

    private var wasCasting: Bool { casting || (endedAt.map { Date().timeIntervalSince($0) < 5 } ?? false) }

    private func rateChanged(_ why: AVPlayer.RateDidChangeReason?) {
        guard wasCasting, let p = player else { return }
        note("rate-\(why?.rawValue ?? "none")")
        guard why == .appBackgrounded, p.rate == 0, toTV, undone < 3, !CastKeeper.plain else { return }
        undone += 1
        p.audiovisualBackgroundPlaybackPolicy = .continuesIfPossible
        p.play()
        note("again")
    }

    private var resumeAfter = false
    private func interrupted(began: Bool, resume: Bool) {
        if began { resumeAfter = wasCasting; if resumeAfter { note("interrupted") }; return }
        if resumeAfter, resume, toTV { player?.play(); note("resumed") }
        resumeAfter = false
    }

    private func left() {
        leftAt = Date()
        undone = 0
        guard wasCasting else { return }
        note("left")
        endGrace()
        grace = UIApplication.shared.beginBackgroundTask(withName: "cast") { [weak self] in
            MainActor.assumeIsolated { self?.note("grace-over"); self?.endGrace() }
        }
    }

    private func back() {
        if leftAt != nil, wasCasting || looks > 0 { note("back") }
        leftAt = nil
        endGrace()
    }

    private func endGrace() {
        guard grace != .invalid else { return }
        UIApplication.shared.endBackgroundTask(grace)
        grace = .invalid
    }

    /// Every 2 s from the player's own timer.
    func tick() {
        guard let p = player else { return }
        let t = p.currentTime().seconds
        guard t.isFinite, t > 0 else { return }
        if casting {
            spot = t
            if leftAt != nil, Date().timeIntervalSince(notedAt) > 30 { note("on") }
            return
        }
        guard looks > 0 else { return }
        looks -= 1
        guard returns, let s = spot, abs(t - s) > 20 else { return }
        looks = 0
        note("jumped-from-\(Int(s))")
        p.seek(to: CMTime(seconds: s, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: CMTime(seconds: 1, preferredTimescale: 600))
    }

    private func note(_ event: String) {
        guard let base = base() else { return }
        notedAt = Date()
        let t = player?.currentTime().seconds ?? 0
        let q = [URLQueryItem(name: "cast", value: event), URLQueryItem(name: "t", value: String(Int(t.isFinite ? t : 0))),
                 URLQueryItem(name: "rate", value: String(Int(player?.rate ?? 0))), URLQueryItem(name: "tv", value: toTV ? "1" : "0"),
                 URLQueryItem(name: "away", value: leftAt == nil ? "0" : "1")]
        Task { _ = try? await RTXAPI(base: base, quick: true).get("note", q) }
    }
}
#endif
