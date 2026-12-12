# Afterglow playback work

This branch pairs with the afterglow-playback worktree of rtx-upscale-stream. Neither the installed apps nor the production server were changed. Keep production, signing, deployment and TestFlight separate from simulator checks. See the companion server's CLAUDE.md for the protocol and tests.

## Phone

* Keep the phone tab bar at five destinations when Live and Sports are available. Movies and TV Shows share Library. The phone Downloads tab has On My iPhone and Latest Movies. The PC queue and request history remain separate. Older tab values are migrated in Sources/App.swift.
* Sources/PhoneLibrary.swift uses the signed-in HolyArrs New & Popular feed. It includes this week's released movies followed by hero and row items. Dedupe by TMDB ID, omit marked upcoming titles and honor more, building and the server's page limit of 20. This is a discovery feed, not a complete dated list of every theatrical release.
* Only an explicit request schedules an eventual phone copy. Requests are scoped to the requesting account. Resolve the TMDB ID against titles with files and require one unambiguous PC title/year match. The app must open at home after import to schedule the transfer. Cancel copy only cancels the phone's interest. It leaves the library request alone.
* Sources/Offline.swift keeps existing files playable until a replacement passes HTTP and byte-count checks. Preserve the optional fields in Codable models for older indexes and background task descriptions. A nonce prevents a late download replacing a requeued one. Quality is a maximum, subject to source dimensions. 1080p remains the legacy default. Both download sessions exclude cellular. The unsigned simulator reported an unknown background transfer error before any file GET. If the background service fails with zero received bytes, no response and no resume data, the active phone makes one foreground attempt with the same URL and validation. Test locked-screen behavior separately. Long-press a saved movie to change its quality.

## Players

* Sources/RTX.swift and Sources/LiveTV.swift track actual media time, initial display readiness and player identity. A deliberate pause must not trigger autoplay. Recovery uses three delays and only resets after healthy playback or a manual action. Failed live feeds advance to spares. Recording, growing-file and On Demand retries use their own endpoints and timelines.
* When a newer film becomes ready during On Demand, keep the old player until the new item is ready and a seek to actual media time plus alignment succeeds. On commit detach the staged candidate BEFORE tearing down the old player. PlayerCore takes over normal film progress, finish, quality, and recovery. Keep the old stream on failure, AirPlay or an unsuitable route.
* Pause a compatible movie for the phone quality menu. Apple TV has a transport menu. Auto, 1080p and 4K filter one master manifest at a time on dual-rendition streams. Single-source streams keep their available picture. The same session is reused with a fresh item at the current position. External playback is left alone.
* Keep recording consent specific to the conflict, and use viewer, order, attempt and prior on starts. Never auto-force a conflict. Stop only the current lease. A device family is a display label. Media time and close events from superseded items must be ignored.
* Resume.swift uses timestamps and only moves a local movie position on a unique match to the PC's stable movie key including year. An unknown ID stays local and backs off. OD clears are timestamped too. PlaybackStats keeps only a local summary with no title, provider URL or account. Picture readiness is AVKit's signal, not a physical display measurement.

## Validation and next step

Use the branch's Screen check workflow for unsigned iPhone and Apple TV builds, logic checks and simulator tours. It skips publishing screenshots to the shared branches on afterglow-playback. Tests use ci/mock_server.py. The small phone-sample.mp4 is synthetic 720p HEVC video with silent AAC. Fixture base URL prefixes cover conflict, fallback, frozen, delayed, join and healthy. Never use a provider login for these tests.

Next, verify these paired changes on a test phone and TV against a staged server before release. Check a background transfer and interrupted quality replacement, airplane-mode replay, a long pause, a feed loss, a recording join and a two-viewer takeover, an On Demand upgrade, subtitles, HDR/SDR, AirPlay and Cast. A physical playback soak remains separate from simulator coverage. Continue in the current thread. No new thread is required.
