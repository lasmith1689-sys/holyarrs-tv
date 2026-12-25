import UIKit
import XCTest

/// Opens every screen against ci/mock_server.py and saves a screenshot of each (plus the accessibility tree)
/// to $SHOTS_DIR, so the layout can be checked by eye without an Apple TV. Each tab is opened by launching
/// with -tab <name>; the title, person and season pages are reached with the Siri Remote. Saved tabs from older
/// layouts (explore, requests, calendar) are launched too, to check where they open now.
final class ScreenTour: XCTestCase {
    private let remote = XCUIRemote.shared
    private var app: XCUIApplication!
    private var step = 0
    private var server: String { ProcessInfo.processInfo.environment["MOCK_SERVER"] ?? "http://127.0.0.1:8799" }

    override func setUp() {
        continueAfterFailure = true
    }

    /// Launches on a tab. Pages are only passed when given: a value passed at launch can't be changed by the app,
    /// so passing one every time would hide what the app itself saves (Home's Browse choice, the Downloads page).
    /// `rtx` / `holyarrs`: another address for that server (a closed port: the PC or HolyArrs not answering).
    private func launch(tab: String, signedIn: Bool = true, explore: String? = nil, page: String? = nil, tvPage: String = "live",
                        rtx: String? = nil, holyarrs: String? = nil) {
        app?.terminate()
        app = XCUIApplication()
        app.launchArguments += ["-holyarrsAddress", holyarrs ?? server, "-rtxAddress", rtx ?? server, "-sportarrAddress", server,
                                "-outsideOn", "YES", "-tab", tab, "-tvPage", tvPage]
        if let explore { app.launchArguments += ["-exploreKind", explore] }
        if let page { app.launchArguments += ["-downloadsPage", page] }
        if signedIn { app.launchArguments += ["-testSignIn", "luke:test-password-1"] }
        app.launch()
        sleep(4)
    }

    /// An assertion that also prints its message, passed or failed, so the run log shows every check made.
    private func check(_ ok: Bool, _ message: String) {
        XCTAssertTrue(ok, message)
        print("CHECK \(ok ? "passed" : "FAILED"): \(message)")
    }

    /// The tab on screen: the tab bar's focused (just launched) or selected button.
    private func tabShown(_ name: String) -> Bool {
        let b = app.tabBars.firstMatch.buttons[name]
        guard b.waitForExistence(timeout: 10) else { return false }
        if b.hasFocus || b.isSelected { return true }
        // Home moves focus from the tab bar to its first Continue Watching card at launch: Home's own content shows.
        return name == "Home" && app.staticTexts["Continue Watching"].waitForExistence(timeout: 5)
    }

    /// The share of a screenshot that is black: about 0.99 for the simulator's boot screen (an Apple logo and a
    /// progress bar on black), under 0.1 for any screen of the app. Measured on a small copy of the picture.
    private func blackShare(_ s: XCUIScreenshot) -> Double {
        guard let cg = s.image.cgImage else { return 0 }
        let w = 96, h = 54
        var px = [UInt8](repeating: 0, count: w * h * 4)
        let drawn: Bool = px.withUnsafeMutableBytes { buf in
            guard let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return false }
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drawn else { return 0 }
        var dark = 0
        for i in stride(from: 0, to: px.count, by: 4) where Int(px[i]) + Int(px[i + 1]) + Int(px[i + 2]) <= 12 { dark += 1 }
        return Double(dark) / Double(w * h)
    }

    /// A screenshot of what the app shows: never the simulator's boot screen or a black frame (run 45216775979 saved
    /// 19 boot screens while the app was on the right page). Retakes for a while, then fails the check.
    private func appScreenshot(wait: Int = 3) -> XCUIScreenshot {
        var s = XCUIScreen.main.screenshot()
        var tries = 0
        while blackShare(s) > 0.95 && tries < wait {
            tries += 1
            sleep(5)
            s = XCUIScreen.main.screenshot()
        }
        return s
    }

    private func shot(_ name: String) {
        step += 1
        let label = String(format: "%02d-%@", step, name)
        let screenshot = appScreenshot()
        let share = blackShare(screenshot)
        check(share <= 0.95, "screenshot \(label) shows the app, not a boot or black screen (black share \(String(format: "%.2f", share)))")
        // No screen wider than the TV (the iPhone film page once was: UITests-iOS/PhoneTour.swift shot()).
        let window = app.windows.firstMatch.frame.width
        let wide = app.scrollViews.allElementsBoundByIndex.map(\.frame).filter { $0.width > window + 1 }
        check(wide.isEmpty, "\(label): nothing wider than the screen (\(Int(window)) pt)"
              + (wide.isEmpty ? "" : ": scroll view \(Int(wide[0].width)) pt at x \(Int(wide[0].minX))"))
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = label
        attachment.lifetime = .keepAlways
        add(attachment)
        if let dir = ProcessInfo.processInfo.environment["SHOTS_DIR"] {
            let folder = URL(fileURLWithPath: dir)
            try? screenshot.pngRepresentation.write(to: folder.appendingPathComponent("\(label).png"))
            try? app.debugDescription.write(to: folder.appendingPathComponent("\(label).txt"), atomically: true, encoding: .utf8)
        }
    }

    private func press(_ b: XCUIRemote.Button, _ n: Int = 1) {
        for _ in 0..<n { remote.press(b); usleep(600_000) }
    }

    /// Moves focus until the element has it.
    @discardableResult
    private func focus(_ e: XCUIElement, _ dir: XCUIRemote.Button, limit: Int = 14) -> Bool {
        for _ in 0..<limit {
            if e.exists && e.hasFocus { return true }
            press(dir)
            usleep(400_000)  // let focus settle before reading it
        }
        return e.exists && e.hasFocus
    }

    /// Presses Down until a card of the row with these titles has focus.
    private func reachRow(_ titles: [String], limit: Int = 6) -> Bool {
        func inRow() -> Bool {
            titles.contains { t in
                let e = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", t)).firstMatch
                return e.exists && e.hasFocus
            }
        }
        for _ in 0..<limit {
            if inRow() { return true }
            press(.down)
            usleep(400_000)
        }
        return inRow()
    }

    /// Release 4: a Top Shelf card's link (afterglow://play) opens straight into the player for that film.
    func testTopShelfLink() {
        launch(tab: "home")
        _ = app.buttons["More info"].waitForExistence(timeout: 15)
        app.open(URL(string: "afterglow://play?id=matrix&t=3120&d=8160&title=The%20Matrix")!)
        // The stand-in PC answers that another screen has its one 4K film: proof the player started for this one.
        check(app.staticTexts["The PC is upscaling Dune for the Apple TV."].waitForExistence(timeout: 20),
              "a Top Shelf link opens the film's player straight from the Home Screen")
        let here = app.buttons["Play here"]
        if !here.hasFocus { _ = focus(here, .left, limit: 2) }
        check(here.hasFocus && darkInk(here) > 0.004, "Play here can be read while focused, inside the player (dark share \(String(format: "%.3f", darkInk(here))))")
        shot("top-shelf-link")
    }

    /// Release 6: Movies (HolyArrs' downloaded films and the PC-only ones) and the Guide grid.
    func testLibraryAndGuide() {
        launch(tab: "movies")
        // This test runs first (alphabetical order): wait out the simulator's boot screen, as testTour does.
        check(blackShare(appScreenshot(wait: 96)) <= 0.95, "the simulator shows the app before the checks start")
        check(app.staticTexts["Movies"].waitForExistence(timeout: 15), "Movies tab")
        check(app.buttons.matching(NSPredicate(format: "label CONTAINS 'Alien'")).firstMatch.waitForExistence(timeout: 10)
              && app.buttons.matching(NSPredicate(format: "label CONTAINS 'The Matrix'")).firstMatch.exists,
              "Movies: HolyArrs' downloaded films and the films only on the PC")
        sleep(3)  // the posters
        shot("movies")
        launch(tab: "tv", tvPage: "guide")
        check(app.staticTexts["Guide"].waitForExistence(timeout: 15), "Live: the Guide page")
        check(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'ESPN: SportsCenter'")).firstMatch.waitForExistence(timeout: 10),
              "the guide shows each channel's programmes (ESPN: SportsCenter)")
        sleep(2)
        shot("guide")
    }

    /// 2026-12-25: Home's questions are answered from Home, and a focused button can be read. The focused element's own
    /// picture is measured: dark text on the white platter (cream on white was the fault).
    func testAsksAndFocus() {
        /// onWhite false: a destructive button, which tvOS lights red instead of white.
        func readable(_ e: XCUIElement, _ what: String, onWhite: Bool = true) {
            check(e.hasFocus, "\(what) has the focus")
            let ink = darkInk(e, onWhite: onWhite)
            check(ink > 0.004, "\(what) can be read while focused (dark share \(String(format: "%.3f", ink)))")
        }
        launch(tab: "home", rtx: server + "/fixture/upgrade")
        _ = app.buttons["More info"].waitForExistence(timeout: 15)
        let allow = app.buttons["Allow"]
        check(allow.waitForExistence(timeout: 10) && app.staticTexts.matching(NSPredicate(format: "label CONTAINS '82 GB free'")).firstMatch.exists,
              "an upgrade waits for an OK on Home, with the free space")
        let no = app.buttons["No thanks"]
        // Down lands on either button of the pair (whichever sits under the shortcut).
        for _ in 0..<6 where !(allow.hasFocus || no.hasFocus) { press(.down); usleep(400_000) }
        print("CHECK note: Down from the shortcuts lands on \(allow.hasFocus ? "Allow" : no.hasFocus ? "No thanks" : "neither")")
        _ = focus(allow, .left, limit: 2)
        readable(allow, "Allow (gold)")
        shot("home-upgrade")
        _ = focus(no, .right, limit: 2)
        readable(no, "No thanks", onWhite: false)
        shot("home-upgrade-no")

        launch(tab: "home")
        _ = app.buttons["More info"].waitForExistence(timeout: 15)
        let clash = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Jaguars at Bears'")).firstMatch
        check(clash.waitForExistence(timeout: 10), "Home asks which of two overlapping games records")
        let shortcut = app.buttons["shortcut-Guide"]
        press(.down)
        if focus(shortcut, .right, limit: 3) || focus(shortcut, .left, limit: 3) { readable(shortcut, "Guide shortcut (glass)") }
        let waiting = app.buttons["home-waiting"]
        check(waiting.waitForExistence(timeout: 10), "Home: asks waiting for an OK are a button")
        if focus(waiting, .down, limit: 8) || focus(waiting, .left, limit: 2) {
            readable(waiting, "waiting for your OK")
            shot("home-asks")
            press(.select)
            check(app.buttons["Approve"].firstMatch.waitForExistence(timeout: 10), "waiting for your OK opens Requests on Waiting")
            check(app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS '139 GB free'")).firstMatch.waitForExistence(timeout: 5),
                  "Requests shows the free space next to Approve")
            let down = app.buttons["Turn down"].firstMatch
            if focus(app.buttons["Open Dune: Part Two"], .down, limit: 5) && focus(down, .right, limit: 4) { readable(down, "Turn down (destructive)", onWhite: false); shot("requests-turn-down") }
        } else {
            check(false, "waiting for your OK can take the focus")
        }
        launch(tab: "downloads")
        check(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'The Last of Us'")).firstMatch.waitForExistence(timeout: 10),
              "Downloads still opens on the downloads list after a question was opened from Home")
        let play = app.buttons["Play now while it downloads"].firstMatch
        if play.waitForExistence(timeout: 15) {
            check(play.frame.width > play.frame.height * 1.5 && play.frame.height < 120, "Downloads: Play now keeps its shape (\(play.frame.size))")
            if focus(play, .down, limit: 4) || focus(play, .left, limit: 4) { readable(play, "Play now (unstyled)") }
            shot("downloads-play-now")
        } else {
            check(false, "Downloads offers Play now while a film downloads")
        }
    }

    /// The share of an element's picture that is dark, sampled inside its middle (its text on the focus platter).
    private func darkInk(_ e: XCUIElement, onWhite: Bool = true) -> Double {
        guard let cg = e.screenshot().image.cgImage else { return 0 }
        let w = 200, h = 60
        var px = [UInt8](repeating: 255, count: w * h * 4)
        px.withUnsafeMutableBytes { buf in
            CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        var dark = 0, light = 0
        for y in (h / 4)..<(h * 3 / 4) {
            for x in (w / 10)..<(w * 9 / 10) {
                let i = (y * w + x) * 4
                let v = (Int(px[i]) + Int(px[i + 1]) + Int(px[i + 2])) / 3
                if v < 110 { dark += 1 } else if v > 190 { light += 1 }
            }
        }
        // Only a lit platter counts: dark pixels on an unlit button prove nothing (a red one is neither dark nor light).
        if !onWhite { let all = h / 2 * (w * 8 / 10); return dark < all / 2 ? Double(dark) / Double(all) : 0 }
        return light > dark ? Double(dark) / Double(dark + light) : 0
    }

    func testTour() {
        // Signed out: the sign-in screen. First, wait for the simulator to show the app at all (up to 8 minutes):
        // a first boot can keep its progress screen up for minutes after the app is running.
        launch(tab: "home", signedIn: false)
        let first = appScreenshot(wait: 96)
        check(blackShare(first) <= 0.95, "the simulator shows the app before the tour starts")
        let plex = app.buttons["Sign in with Plex"]
        XCTAssertTrue(plex.waitForExistence(timeout: 10), "sign-in screen with Plex")
        shot("sign-in")
        // Sign in with Plex: the stand-in answers "waiting" once, then approves.
        focus(plex, .up, limit: 4)
        press(.select)
        XCTAssertTrue(app.images["QR code for Plex sign-in"].waitForExistence(timeout: 8), "Plex QR code")
        shot("plex-qr")
        XCTAssertTrue(app.buttons["More info"].waitForExistence(timeout: 20), "signed in through Plex")
        shot("plex-signed-in")

        // Home with its hero and rows.
        launch(tab: "home")
        XCTAssertTrue(app.buttons["More info"].waitForExistence(timeout: 15), "home hero")
        // The stand-in PC says the IPTV plan runs out in 9 days: Home warns.
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'Runs out in 9 days'")).firstMatch
            .waitForExistence(timeout: 10), "subscription warning on Home")
        let bar = app.tabBars.firstMatch
        let tabs = bar.buttons.allElementsBoundByIndex.map(\.label)
        check(tabs == ["Home", "Live", "TV Shows", "Movies", "Sports", "Search", "Settings"],
              "Apple TV tab bar: Home, Live, TV Shows, Movies, Sports, then Search and Settings (found \(tabs))")
        let widths = Dictionary(bar.buttons.allElementsBoundByIndex.map { ($0.label, $0.frame.width) }, uniquingKeysWith: { a, _ in a })
        check(["Search", "Settings"].allSatisfy { (widths[$0] ?? 999) < 70 }
              && ["Home", "Live", "TV Shows", "Movies", "Sports"].allSatisfy { (widths[$0] ?? 0) > 80 },
              "Apple TV tab bar: the media tabs as text, Search and Settings as icons (widths \(widths))")
        let settingsTab = bar.buttons["Settings"]
        check(settingsTab.exists && settingsTab.frame.maxX <= app.frame.maxX - 40 && bar.buttons["Home"].frame.minX >= 40,
              "Apple TV tab bar fits on screen, Settings included (Settings ends at \(settingsTab.frame.maxX))")
        shot("home")
        press(.down, 3)
        shot("home-rows")

        // A Library movie's page (The Matrix: in the RTX library too, so Play in 4K shows).
        launch(tab: "home")
        _ = app.buttons["More info"].waitForExistence(timeout: 15)
        let matrix = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'The Matrix'")).firstMatch
        let resumeCard = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Resume The Matrix'")).firstMatch
        XCTAssertTrue(resumeCard.waitForExistence(timeout: 10), "Continue Watching card for the part-watched Matrix")
        // At launch focus is on the first Continue Watching card; Down goes to the shortcuts (Release 6), then to Just
        // arrived (The Matrix is its first card).
        sleep(1)
        check(resumeCard.hasFocus, "the Apple TV starts on the first Continue Watching card")
        if !resumeCard.hasFocus { _ = reachRow(["Resume The Matrix"]) }
        press(.down)
        check(app.buttons["shortcut-Guide"].hasFocus || app.buttons["shortcut-Live & On Demand"].hasFocus,
              "Down from Continue Watching: the Home shortcuts")
        // Under the shortcuts come the questions (overlapping games, asks waiting), then Just arrived.
        _ = reachRow(["The Matrix", "Breaking Bad"], limit: 10)
        if focus(matrix, .left, limit: 3) {
            press(.select)
            // The stand-in PC has The Matrix part-watched, so it offers Resume (and Start over) instead of Play.
            XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Resume in 4K'")).firstMatch.waitForExistence(timeout: 10),
                          "Resume in 4K on a part-watched film")
            XCTAssertTrue(app.buttons["Start over"].exists, "Start over next to Resume")
            XCTAssertTrue(app.buttons["Play outside"].exists, "Play outside next to Play in 4K")
            XCTAssertTrue(app.buttons["Play now while it downloads"].waitForExistence(timeout: 10),
                          "the 4K copy coming in shows on the page, playable while it downloads")
            sleep(2)
            shot("title-movie")
            // Release 4: Back from a page lands on the card it was opened from.
            press(.menu)
            sleep(2)
            check(matrix.hasFocus, "Back from a film's page returns focus to its card on Home")
            if !matrix.hasFocus { _ = focus(matrix, .left, limit: 3) }
            press(.select)
            _ = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Resume in 4K'")).firstMatch.waitForExistence(timeout: 10)
            sleep(1)
            press(.down, 2)
            shot("title-cast")
            let person = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Keanu Reeves'")).firstMatch
            if focus(person, .down, limit: 4) {
                press(.select)
                sleep(3)
                shot("person")
            }
        } else {
            XCTFail("could not focus The Matrix on Home")
        }

        // A show's season opens its episodes full screen, and nothing of the show's page may show through it
        // (build 331 drew the episode list over the page, Nov 26 2026). Breaking Bad sits next to The Matrix.
        launch(tab: "home")
        let show = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Breaking Bad'")).firstMatch
        _ = reachRow(["The Matrix", "Breaking Bad"], limit: 10)
        if focus(show, .right, limit: 4) {
            press(.select)
            check(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Resume S5 E3'")).firstMatch.waitForExistence(timeout: 10),
                  "Breaking Bad's page offers Resume S5 E3")
            let season = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Season 5'")).firstMatch
            var found = false
            for _ in 0..<6 where !found {
                press(.down)
                found = focus(season, .right, limit: 6)
            }
            if found {
                press(.select)
                sleep(3)
                check(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Play S5 E4'")).firstMatch.waitForExistence(timeout: 10),
                      "Season 5's episodes open full screen: Play S5 E4")
                shot("show-episodes")
                // Up next (2026-11-29): an episode that ends offers the next one, with the focus on Play now; the
                // next one plays in the same player and offers the one after it; Back returns to the episodes.
                let e4 = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Play S5 E4'")).firstMatch
                if focus(e4, .down, limit: 8) {
                    press(.select)
                    let playNow = app.buttons["upnext-play"]
                    check(playNow.waitForExistence(timeout: 60)
                          && app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'S5 E5'")).firstMatch.exists,
                          "S5 E4 ended: Up next offers S5 E5")
                    sleep(1)
                    check(playNow.hasFocus, "Up next: the focus is on Play now")
                    shot("up-next")
                    press(.select)
                    check(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'S5 E6'")).firstMatch.waitForExistence(timeout: 60),
                          "Play now played S5 E5 to its end, which offers S5 E6")
                    if focus(app.buttons["upnext-back"], .right, limit: 3) { press(.select) }
                    check(e4.waitForExistence(timeout: 15), "Back from Up next returns to the season's episodes")
                } else {
                    check(false, "Play S5 E4 can be focused in the season's episodes")
                }
                press(.menu)
                sleep(1)
            } else {
                XCTFail("no Season 5 card on Breaking Bad's page")
            }
        } else {
            XCTFail("could not focus Breaking Bad on Home")
        }

        // The PC not answering (a closed port): the last good lists stay, the TV tab stays, Home says so.
        launch(tab: "home", rtx: "http://127.0.0.1:9")
        check(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Resume The Matrix'")).firstMatch.waitForExistence(timeout: 15),
              "PC not answering: Continue Watching keeps The Matrix")
        check(app.staticTexts["PC not answering"].waitForExistence(timeout: 25), "PC not answering: Home says so")
        check(app.tabBars.firstMatch.buttons["Live"].exists, "PC not answering: the Live tab stays")
        shot("home-pc-down")
        // HolyArrs not answering: the tabs and Home (with the PC's rows), not the sign-in screen.
        launch(tab: "home", holyarrs: "http://127.0.0.1:9")
        check(app.staticTexts["HolyArrs not answering"].waitForExistence(timeout: 25), "HolyArrs not answering: Home says so")
        check(!app.buttons["Sign in with Plex"].exists && app.tabBars.firstMatch.buttons["Home"].exists,
              "HolyArrs not answering: the app opens on its tabs, not the sign-in screen")
        check(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Resume The Matrix'")).firstMatch.exists,
              "HolyArrs not answering: Continue Watching still plays from the PC")
        shot("home-holyarrs-down")

        // Explore is Browse on Home now: a saved "explore" opens Home; Music is one press from there.
        launch(tab: "explore")
        check(tabShown("Home"), "saved tab explore opens Home")
        _ = app.buttons["More info"].waitForExistence(timeout: 15)
        let kinds = ["all", "movies", "shows", "music"].map { app.buttons["browse-\($0)"] }
        var reached = false
        for _ in 0..<24 {
            if kinds.contains(where: { $0.exists && $0.hasFocus }) { reached = true; break }
            press(.down)
            usleep(400_000)
        }
        check(reached && focus(kinds[0], .left, limit: 4), "Browse on Home, under Home's rows, reached with the remote")
        check(kinds[0].isSelected, "Browse starts on All")
        sleep(1)
        shot("explore")
        press(.down, 5)
        shot("explore-rows")
        launch(tab: "home")
        _ = app.buttons["More info"].waitForExistence(timeout: 15)
        for _ in 0..<24 where !kinds.contains(where: { $0.exists && $0.hasFocus }) {
            press(.down)
            usleep(400_000)
        }
        if focus(kinds[3], .right, limit: 4) {
            press(.select)
            sleep(2)
            check(kinds[3].isSelected && app.staticTexts["Top albums"].waitForExistence(timeout: 10), "Music one press from Home: its rows")
        } else {
            XCTFail("could not focus Music in Browse")
        }
        shot("explore-music")

        // Sports (Sportarr): ready to watch, downloading, the next two weeks, leagues; an event with Play in 4K.
        launch(tab: "sports")
        XCTAssertTrue(app.staticTexts["Ready to watch"].waitForExistence(timeout: 15), "sports: ready to watch")
        shot("sports")
        press(.down, 4)
        shot("sports-rows")
        launch(tab: "sports")
        _ = app.staticTexts["Ready to watch"].waitForExistence(timeout: 15)
        let race = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Las Vegas Grand Prix - Race'")).firstMatch
        // Tab bar -> down past the live rows to Ready to watch (the race is its first card).
        press(.down)
        sleep(1)
        if focus(race, .down, limit: 10) || focus(race, .left, limit: 3) {
            press(.select)
            XCTAssertTrue(app.buttons["Play in 4K"].waitForExistence(timeout: 10), "Play in 4K on a downloaded race")
            sleep(2)
            shot("sports-event")
        } else {
            XCTFail("could not focus the Las Vegas race")
        }

        // Live TV: the live part of Sports, then the TV tab's short lineup with what's on now.
        launch(tab: "sports")
        XCTAssertTrue(app.staticTexts["Your teams"].waitForExistence(timeout: 15), "sports: your teams live")
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Saints at Bears'")).firstMatch.exists, "the Bears game")
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'NFL RedZone' AND label ENDSWITH 'pinned'")).firstMatch.exists,
                      "NFL RedZone pinned in Your teams")
        shot("sports-live")
        press(.down, 2)
        shot("sports-live-crests")
        launch(tab: "tv")
        XCTAssertTrue(app.staticTexts["Live TV"].waitForExistence(timeout: 15), "TV tab")
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'ESPN'")).firstMatch.waitForExistence(timeout: 10), "a channel in the lineup")
        shot("tv")
        press(.down, 4)
        shot("tv-rows")

        // On Demand: the plan's films and series, a film part-way through (Resume), a series' episodes.
        launch(tab: "tv", tvPage: "ondemand")
        XCTAssertTrue(app.staticTexts["New releases"].waitForExistence(timeout: 15), "On Demand rows")
        shot("tv-ondemand")
        let odyssey = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'The Odyssey'")).firstMatch
        // Down from the tab bar past the Live / On Demand picker (never sideways there: that would switch pages)
        // into the first row, then left to its first card.
        if reachRow(["The Odyssey", "Nimrods", "The Fix", "Heartland", "Kalocsa", "The Beast"]) && focus(odyssey, .left, limit: 7) {
            press(.select)
            XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Resume'")).firstMatch.waitForExistence(timeout: 10),
                          "Resume on a part-watched On Demand film")
            XCTAssertTrue(app.buttons["Start over"].exists, "Start over next to Resume")
            sleep(2)
            shot("ondemand-movie")
        } else {
            XCTFail("could not focus The Odyssey in On Demand")
        }
        launch(tab: "tv", tvPage: "ondemand")
        _ = app.staticTexts["New series"].waitForExistence(timeout: 15)
        let farm = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'The Witch Farm'")).firstMatch
        if reachRow(["The Witch Farm", "Slow Horses", "Severance"]) && focus(farm, .left, limit: 4) {
            press(.select)
            XCTAssertTrue(app.buttons["Season 2"].waitForExistence(timeout: 10), "a series' seasons")
            XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Episode 1'")).firstMatch.exists, "its episodes")
            sleep(2)
            shot("ondemand-series")
        } else {
            XCTFail("could not focus The Witch Farm in On Demand")
        }

        // Search, Downloads (opens on the downloads list; Requests and Calendar inside; saved tabs for those open
        // their page), Settings.
        launch(tab: "search")
        shot("search")
        launch(tab: "downloads")
        check(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'The Last of Us'")).firstMatch
            .waitForExistence(timeout: 10), "a saved Downloads tab opens the downloads list from Home")
        launch(tab: "requests")
        check(app.tabBars.firstMatch.buttons["Home"].waitForExistence(timeout: 10), "saved tab requests opens Downloads from Home")
        check(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Dune: Part Two'")).firstMatch.waitForExistence(timeout: 10),
              "saved tab requests opens the Requests page: an ask waiting for an OK")
        shot("requests-waiting")
        launch(tab: "downloads", page: "downloads")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'The Last of Us'")).firstMatch.waitForExistence(timeout: 10), "a download")
        shot("downloads")
        launch(tab: "calendar")
        check(app.staticTexts["Coming up"].waitForExistence(timeout: 10), "saved tab calendar opens Calendar inside Downloads")
        shot("calendar")
        // Watched (2026-11-30): everything watched to the end, newest first; an episode deleted from the PC the day
        // after it was watched offers Download again (the PC's GET /watched/again).
        launch(tab: "downloads", page: "watched")
        check(app.staticTexts["S5 E2 \u{00B7} Madrigal"].waitForExistence(timeout: 10) && app.staticTexts["S5 E6 \u{00B7} Buyout"].exists,
              "Watched lists the episodes watched to the end")
        // S5 E6 was due for the day-after delete: an earlier launch deleted it with its own HolyArrs sign-in
        // (Sources/AutoDelete.swift; the stand-in takes only the exact delete) and told the PC, which now shows it gone.
        check(app.staticTexts.matching(NSPredicate(format: "label == 'DELETED'")).count == 2,
              "the app deleted the episode due for the day-after delete, and the PC shows it gone")
        let again = app.buttons["downloadAgain-e:tmdb1396:s05e02"]
        check(again.waitForExistence(timeout: 5)
              && app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'downloadAgain-'")).count == 2,
              "only the deleted episodes offer Download again (not the kept one, not the film)")
        if focus(again, .down) { press(.select) } else { check(false, "Download again can take focus") }
        check(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Searching for Breaking Bad S5 E2'")).firstMatch
            .waitForExistence(timeout: 10), "Download again asks the PC and says it is searching")
        shot("watched")
        launch(tab: "settings")
        shot("settings")
        press(.down, 6)
        shot("settings-subscriptions")
    }
}
