import XCTest

/// The Transmission tab plays a channel at once, full screen, with no page of channels first
/// (owner, 2026-11-28: "transmission should start the stream of channels not showing the page, the
/// guide will do that work"). The counts sit on the guide's top line, and Back from the player
/// leaves a plain screen whose focus is the top bar, where Select on the tab plays again.
final class TransmissionTitleUITests: XCTestCase {
    private var schedule: String {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/programming-2026-11-08.json").path
    }

    /// `wayGuide`: the guide comes up full screen on the way in and out, as on a real launch. The
    /// tests about the picture alone start without it.
    private func launch(last: Int, wayGuide: Bool = false) -> XCUIApplication {
        let app = XCUIApplication()
        // 0: no last channel, so the first-channel rule decides.
        app.launchArguments = ["-kjskin", "grove", "-kjtab", "transmission", "-kjschedulefile", schedule,
                               "-kjnow", "2026-11-08T12:10:00+05:00", "-kj.transmission.lastChannel", "\(last)"]
            + (wayGuide ? [] : ["-kjnowayguide", "YES"])
        kjLaunch(app)
        return app
    }

    /// With no last channel the tab opens the lowest-numbered channel on air with a picture:
    /// Channel 1 is off air in the fixture at this hour, so not Channel 1.
    func testTheTabPlaysAChannelAtOnce() {
        let app = launch(last: 0)
        let channel = app.descendants(matching: .any)["transmissionChannel"]
        XCTAssertTrue(channel.waitForExistence(timeout: 30), "the tab plays a channel with no press on a page")
        // Channels 1 to 4 are off air at 12:10 in the fixture and 5 plays a picture (Saang Mahfil E Milad).
        XCTAssertEqual(channel.label, "5", "the lowest-numbered channel on air with a picture opens")
        XCTAssertFalse(app.buttons["transmission-channel-1"].exists, "no page of channel cards")
        kjScreenshot("transmission-plays-at-once", app: app)
    }

    /// The last channel watched is the one the tab opens: 8, not the 5 the first-channel rule picks.
    func testTheTabOpensTheLastChannelWatched() {
        let app = launch(last: 8)
        let channel = app.descendants(matching: .any)["transmissionChannel"]
        XCTAssertTrue(channel.waitForExistence(timeout: 30))
        XCTAssertEqual(channel.label, "8", "the last channel watched opens, not the first-channel rule's 5")
    }

    /// The station's counts are on the guide's top line; there is no channel count.
    func testTheGuideCarriesTheCounts() {
        let app = launch(last: 5)
        XCTAssertTrue(app.descendants(matching: .any)["transmissionChannel"].waitForExistence(timeout: 30))
        kjPause(12)
        XCUIRemote.shared.press(.down)
        let guide = app.descendants(matching: .any)["transmissionGuide"]
        XCTAssertTrue(guide.waitForExistence(timeout: 5), "Down opens the guide")
        kjPause(1.5)
        let counts = guide.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Khajistan Transmission' AND label CONTAINS 'programmes' AND label CONTAINS 'hours'")).firstMatch
        XCTAssertTrue(counts.exists, "the guide's top line carries the programmes and the hours")
        XCTAssertFalse(counts.label.contains("channels"), "no channel count: the rows show the channels: \(counts.label)")
        XCTAssertLessThan(counts.frame.maxY, app.frame.height * 0.4, "the counts sit in the guide's top band")
        kjScreenshot("transmission-guide-counts", app: app)
    }

    /// The tab opens on the guide, full screen, the channel in its window; Back from the picture
    /// brings the guide back, and Back from that guide goes to the Receiver (owner, 2026-12-11:
    /// "when transmission is clicked on apple tv it should show the guide on full screen first,
    /// same when you exit transmission"). The tab, pressed again, opens on the guide again.
    /// The guide fills the screen: a guide drawn as a panel over the picture is not the
    /// full-screen guide the owner asked for (CodeRabbit, 2026-12-13).
    private func assertFullScreen(_ element: XCUIElement, in app: XCUIApplication, _ message: String,
                                  file: StaticString = #filePath, line: UInt = #line) {
        let g = element.frame, a = app.frame
        XCTAssertTrue(g.width >= a.width * 0.95 && g.height >= a.height * 0.95, "\(message): guide \(g) in \(a)",
                      file: file, line: line)
    }

    func testTheGuideComesUpOnTheWayInAndOut() {
        let app = launch(last: 5, wayGuide: true)
        let guide = app.descendants(matching: .any)["transmissionGuide"]
        XCTAssertTrue(guide.waitForExistence(timeout: 30), "the tab opens on the guide")
        XCTAssertTrue(app.descendants(matching: .any)["guidePictureWindow"].exists, "the channel plays in the guide's window")
        assertFullScreen(guide, in: app, "the guide opens full screen")
        kjScreenshot("transmission-guide-on-entry", app: app)
        // The guide opens on the programme on now, lit; Select on it closes the guide onto the
        // picture (a channel's own cell would only tune the window).
        kjPause(1.5)
        XCUIRemote.shared.press(.select)
        XCTAssertTrue(guide.waitForNonExistence(timeout: 15), "a channel chosen in the guide opens full screen")
        kjPause(12)
        // Back: lets go of the strip if it shows, then the guide comes up again.
        for _ in 0..<3 where !guide.exists { XCUIRemote.shared.press(.menu); kjPause(1.5) }
        XCTAssertTrue(guide.exists, "Back from the picture brings the guide up first")
        assertFullScreen(guide, in: app, "the guide comes back full screen")
        kjScreenshot("transmission-guide-on-exit", app: app)
        XCUIRemote.shared.press(.menu)
        XCTAssertTrue(guide.waitForNonExistence(timeout: 10), "Back from that guide closes the player")
        XCTAssertTrue(app.descendants(matching: .any)["receiverLiveNow"].waitForExistence(timeout: 15),
                      "Back lands on the Receiver")
        let tab = app.buttons["nav-transmission"]
        for _ in 0..<6 where !kjFocusKey(app).hasPrefix("nav-") { XCUIRemote.shared.press(.up); kjPause(0.5) }
        for _ in 0..<6 where !tab.hasFocus { XCUIRemote.shared.press(.right); kjPause(0.5) }
        XCTAssertTrue(tab.hasFocus, "TRANSMISSION is reachable in the top bar: \(kjFocusKey(app))")
        XCUIRemote.shared.press(.select)
        XCTAssertTrue(guide.waitForExistence(timeout: 15), "Select on the tab opens on the guide again")
    }

    /// Back from the player goes to the Receiver, not to a page under the player (owner,
    /// 2026-12-07: "when i exit transmission on apple tv it should go straight to reciever").
    func testBackGoesToTheReceiver() {
        let app = launch(last: 5)
        let channel = app.descendants(matching: .any)["transmissionChannel"]
        XCTAssertTrue(channel.waitForExistence(timeout: 30))
        kjPause(12)
        XCUIRemote.shared.press(.menu)
        XCTAssertTrue(channel.waitForNonExistence(timeout: 10), "Back closes the player")
        XCTAssertTrue(app.descendants(matching: .any)["receiverLiveNow"].waitForExistence(timeout: 15),
                      "Back lands on the Receiver")
        XCTAssertFalse(app.buttons["transmissionWatch"].exists, "no Transmission page with a lone Watch")
        kjPause(2)
        XCTAssertFalse(channel.exists, "the channel does not start again by itself")
        kjScreenshot("transmission-after-back", app: app)
        // TRANSMISSION in the top bar plays the channel left (owner, 2026-11-28: "when i hit
        // transmission it should go straight to a channel").
        let tab = app.buttons["nav-transmission"]
        for _ in 0..<6 where !kjFocusKey(app).hasPrefix("nav-") { XCUIRemote.shared.press(.up); kjPause(0.5) }
        for _ in 0..<6 where !tab.hasFocus { XCUIRemote.shared.press(.right); kjPause(0.5) }
        XCTAssertTrue(tab.hasFocus, "TRANSMISSION is reachable in the top bar: \(kjFocusKey(app))")
        XCUIRemote.shared.press(.select)
        XCTAssertTrue(channel.waitForExistence(timeout: 15), "Select on the tab plays a channel")
        XCTAssertEqual(channel.label, "5", "the channel left is the one it plays")
    }
}
