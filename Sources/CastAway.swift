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
