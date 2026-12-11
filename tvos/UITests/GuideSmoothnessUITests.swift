import XCTest

/// The Receiver guide under the remote, for measuring: opens an Indus television channel, opens
/// the guide with Down, then walks it the way a viewer does (quick presses down and up, a region
/// turn each way, Menu and Down again, a still moment) with the frame meter on, and screenshots at
/// each step. A one-frame blink is below what a screenshot can catch: the proof for those is a
/// recording of this walk read frame by frame (PR notes).
final class GuideSmoothnessUITests: XCTestCase {
    override func setUpWithError() throws { continueAfterFailure = false }

    func testWalkTheGuide() throws {
        let app = XCUIApplication()
        app.launchArguments += ["-kjskin", "day", "-kjframemeter", "YES"]
        kjLaunch(app)
        let regions = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'region-'"))
        XCTAssertTrue(regions.firstMatch.waitForExistence(timeout: 60))
        XCTAssertTrue(kjFocusRegion(app, "indus"))
        XCUIRemote.shared.press(.select)
        let tv = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'channel-'"))
        XCTAssertTrue(tv.firstMatch.waitForExistence(timeout: 60))
        kjPause(2)
        let focused = tv.matching(NSPredicate(format: "hasFocus == true")).firstMatch
        for _ in 0..<8 where !focused.exists { XCUIRemote.shared.press(.down); kjPause(0.4) }
        XCUIRemote.shared.press(.select)
        let current = app.staticTexts["currentChannel"]
        XCTAssertTrue(current.waitForExistence(timeout: 15))
        kjPause(6)
        let guide = app.descendants(matching: .any)["receiverGuide"]
        for _ in 0..<3 where !guide.exists { XCUIRemote.shared.press(.down); kjPause(1.5) }
        XCTAssertTrue(guide.waitForExistence(timeout: 5))
        let meter = app.staticTexts["frameMeter"]
        func mark(_ name: String) {
            print("KJGUIDE \(name) \(meter.exists ? meter.label : "-")")
            kjScreenshot("smooth-\(name)", app: app)
        }
        kjPause(2); mark("open")
        let lit = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'guide-' AND selected == true")).firstMatch
        XCTAssertTrue(lit.exists, "a row is lit when the guide opens")
        let opened = lit.identifier
        for _ in 0..<8 { XCUIRemote.shared.press(.down); kjPause(0.25) }
        kjPause(1); mark("down8")
        XCTAssertTrue(lit.exists && lit.identifier != opened, "Down moves the lit row: \(opened) → \(lit.exists ? lit.identifier : "none")")
        for _ in 0..<4 { XCUIRemote.shared.press(.up); kjPause(0.25) }
        kjPause(1); mark("up4")
        XCUIRemote.shared.press(.right); kjPause(0.3); mark("right-0.3s")
        kjPause(3); mark("right-3s")
        XCUIRemote.shared.press(.left); kjPause(0.3); mark("left-0.3s")
        kjPause(3); mark("left-3s")
        XCUIRemote.shared.press(.menu); kjPause(2); mark("closed")
        XCTAssertFalse(guide.exists, "Menu closes the guide")
        XCUIRemote.shared.press(.down); kjPause(2); mark("reopened")
        XCTAssertTrue(guide.exists, "Down opens it again")
        XCTAssertTrue(lit.exists, "a row is lit after the guide opens again")
        let before = lit.identifier
        kjPause(5); mark("still")
        XCTAssertTrue(guide.exists, "the guide stays open while nothing is pressed")
        XCTAssertTrue(lit.exists && lit.identifier == before, "the lit row does not move by itself")
        XCUIRemote.shared.press(.select); kjPause(4); mark("picked")
    }
}
