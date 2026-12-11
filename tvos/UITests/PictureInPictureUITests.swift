import XCTest

/// Picture in picture on the Receiver. A television channel opens; Up lights CC and Right
/// walks the strip to PiP; Select puts the picture in a corner and the player screen closes on
/// the region page. Opening another channel closes the window (one signal at a time).
/// Only a real Apple TV runs it, and there with `TEST_RUNNER_KJ_LIVE_RECEIVER=1`: the local test
/// video is a file on the Mac, which the device cannot read, so no channel plays without it.
final class PictureInPictureUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
        try XCTSkipUnless(kjLiveMedia, "picture in picture needs live media: the local test video is a file on the Mac, which a device cannot read")
    }

    func testPictureGoesToTheCorner() throws {
        let app = XCUIApplication()
        kjLaunch(app)
        let regions = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'region-'"))
        XCTAssertTrue(regions.firstMatch.waitForExistence(timeout: 60))
        XCTAssertTrue(kjFocusRegion(app, "indus"), "focus must reach indus in the region list")
        XCUIRemote.shared.press(.select)

        let tv = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'channel-'"))
        XCTAssertTrue(tv.firstMatch.waitForExistence(timeout: 60))
        kjPause(2)
        let focusedChannel = tv.matching(NSPredicate(format: "hasFocus == true")).firstMatch
        for _ in 0..<8 where !focusedChannel.exists { XCUIRemote.shared.press(.down); kjPause(0.4) }
        XCTAssertTrue(focusedChannel.exists, "the remote reaches a channel")
        XCUIRemote.shared.press(.select)

        let current = app.staticTexts["currentChannel"]
        XCTAssertTrue(current.waitForExistence(timeout: 15))
        // A dead carrier is a skip, not a picture-in-picture failure.
        try kjTuneUntilPlaying(app)
        let pipControl = app.buttons["pipControl"]
        let captions = app.buttons["captionsControl"]
        XCTAssertTrue(captions.waitForExistence(timeout: 30), "the strip shows once the channel plays")
        let first = current.label
        // PiP sits in the same strip as CC, so it is there now or not at all. The Apple TV
        // simulator answers isPictureInPictureSupported() with false (Xcode 27, 2026-11-06) and
        // the strip leaves PiP out; only a real Apple TV can run the rest.
        #if targetEnvironment(simulator)
        guard pipControl.exists else { throw XCTSkip("this device has no picture in picture") }
        #else
        XCTAssertTrue(pipControl.exists, "a real Apple TV shows picture in picture in the strip")
        #endif
        kjPause(3)
        // Up wakes the strip and lights CC; PiP sits at the end of it.
        XCUIRemote.shared.press(.up)
        kjPause(0.6)
        for _ in 0..<5 where !pipControl.isSelected { XCUIRemote.shared.press(.right); kjPause(0.6) }
        XCTAssertTrue(pipControl.isSelected, "Right walks the strip to PiP, after CC, Like and Guide")
        XCUIRemote.shared.press(.select)

        XCTAssertTrue(current.waitForNonExistence(timeout: 15), "the player screen closes behind the window")
        XCTAssertTrue(tv.firstMatch.waitForExistence(timeout: 10), "the region page is back")
        XCTAssertFalse(app.descendants(matching: .any)["radioBar"].exists, "a picture in the corner shows no radio bar")
        kjPause(3)
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = "pip-corner"
        shot.lifetime = .keepAlways
        add(shot)

        // Another channel: the window closes as the new signal starts. A different one, so the
        // app's own stop reopening the first channel (AVKit's restore) cannot pass for this.
        XCUIRemote.shared.press(.right)
        kjPause(0.6)
        XCUIRemote.shared.press(.select)
        XCTAssertTrue(current.waitForExistence(timeout: 15), "a channel opens over the region")
        kjPause(2)
        XCTAssertNotEqual(current.label, first, "the channel chosen opens, not the one in the window")
        kjPause(4)
        let after = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        after.name = "pip-closed-by-next-channel"
        after.lifetime = .keepAlways
        add(after)
    }

    /// A radio left playing under the screens set the session to playback with its own mode. A
    /// television channel opened after it must still go to the corner (Fable round 3).
    func testPictureAfterARadio() throws {
        let app = XCUIApplication()
        kjLaunch(app)
        let regions = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'region-'"))
        XCTAssertTrue(regions.firstMatch.waitForExistence(timeout: 60))
        XCTAssertTrue(kjFocusRegion(app, "indus"), "focus must reach indus in the region list")
        XCUIRemote.shared.press(.select)

        let radio = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'channel-radio-'")).firstMatch
        XCTAssertTrue(radio.waitForExistence(timeout: 60), "the region carries a radio")
        XCTAssertTrue(kjFocus(radio, app: app), "the remote reaches the radio")
        XCUIRemote.shared.press(.select)
        let state = app.staticTexts["playerState"]
        XCTAssertTrue(state.waitForExistence(timeout: 20), "the radio opens")
        let playing = NSPredicate { _, _ in state.label == "Playing" }
        guard XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: playing, object: nil)], timeout: 30) == .completed else {
            let why = "the radio did not play on this runner (\(state.label))"
            // The local test sound always plays: if it did not, the test media is broken.
            guard kjLiveMedia else { XCTFail(why); return }
            throw XCTSkip(why)
        }
        kjPause(3)
        XCUIRemote.shared.press(.menu)   // the radio keeps playing under the screens

        let tv = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'channel-' AND NOT (identifier BEGINSWITH 'channel-radio-') AND label CONTAINS 'live picture'")).firstMatch
        XCTAssertTrue(tv.waitForExistence(timeout: 20), "the region page is back with its television")
        XCTAssertTrue(kjFocus(tv, app: app), "the remote reaches a television channel")
        XCUIRemote.shared.press(.select)
        let current = app.staticTexts["currentChannel"]
        XCTAssertTrue(current.waitForExistence(timeout: 15))
        try kjTuneUntilPlaying(app)
        XCTAssertTrue(app.buttons["captionsControl"].waitForExistence(timeout: 30), "the strip shows once the channel plays")
        let pipControl = app.buttons["pipControl"]
        #if targetEnvironment(simulator)
        guard pipControl.exists else { throw XCTSkip("this device has no picture in picture") }
        #else
        XCTAssertTrue(pipControl.exists, "a real Apple TV shows picture in picture in the strip")
        #endif
        kjPause(3)
        XCUIRemote.shared.press(.up)   // lights CC
        kjPause(0.6)
        for _ in 0..<5 where !pipControl.isSelected { XCUIRemote.shared.press(.right); kjPause(0.6) }
        XCTAssertTrue(pipControl.isSelected, "Right walks the strip to PiP")
        XCUIRemote.shared.press(.select)
        XCTAssertTrue(current.waitForNonExistence(timeout: 15), "the window opens after a radio, and the player closes behind it")
        kjPause(3)
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = "pip-after-radio"
        shot.lifetime = .keepAlways
        add(shot)
    }
}
