import XCTest

/// The Reading Room with the Siri Remote, in each of the three skins: the shelf, a free title opened to
/// its issues, a page turned twice and zoomed, and the refusals the page server gives (the members'
/// gate, the account gate, a rights-held title). A screenshot is kept at each stop.
///
/// The shelf and the pages come from the live catalogue RPC and page server with the public key. The
/// language tabs come from data/rr-modules.json, which is behind the site password; a test does not hold
/// it, so TEST_RUNNER_KJ_FILMS_ORIGIN (a local server of the archive tree, as the Screening Room tests
/// use) gives the app that file through `-kjfilms`. Without it the room is one tab of every title in a row
/// per region, and every assertion here still holds.
final class ReadingRoomUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    private let skins = ["day", "grove", "smut"]

    private func launch(skin: String, extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        // Each run starts with no Continue: what an earlier run read would head the room and push
        // the shelves this test walks below the first screen.
        var arguments = ["-kjtab", "reading", "-kjskin", skin, "-kjforgetplaces", "YES"] + extra
        if let origin = ProcessInfo.processInfo.environment["KJ_FILMS_ORIGIN"], !origin.isEmpty {
            arguments += ["-kjfilms", origin]
        }
        app.launchArguments = arguments
        kjLaunch(app)
        return app
    }

    private func cards(_ app: XCUIApplication, tagged tag: String? = nil) -> XCUIElementQuery {
        if let tag {
            return app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'rr-title-' AND label CONTAINS[c] %@", tag))
        }
        return app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'rr-title-'"))
    }

    /// Walks down the shelf until a card carrying the access line exists, and gives it focus.
    private func focusCard(_ app: XCUIApplication, tagged tag: String) -> XCUIElement? {
        for _ in 0..<45 {
            let card = cards(app, tagged: tag).firstMatch
            if card.exists, kjFocus(card, app: app, limit: 25) { return card }
            XCUIRemote.shared.press(.down)
            kjPause(0.6)
        }
        return nil
    }

    /// Opens the focused card to its issues and the first issue to its reader.
    private func openFirstIssue(_ app: XCUIApplication, shot: String? = nil) -> XCUIElement? {
        XCUIRemote.shared.press(.select)
        guard app.staticTexts["rrTitleSummary"].waitForExistence(timeout: 20) else { return nil }
        let issue = app.buttons["rr-issue-0"]
        guard issue.waitForExistence(timeout: 20), kjFocus(issue, app: app) else { return nil }
        kjPause(4)
        if let shot { kjScreenshot(shot, app: app) }
        XCUIRemote.shared.press(.select)
        return issue
    }

    private func readerState(_ app: XCUIApplication) -> String {
        (app.buttons["rrReaderSurface"].value as? String) ?? ""
    }

    /// Waits for the reader to hold `position` with a page on it. Returns the state it settled on.
    @discardableResult
    private func waitForPage(_ app: XCUIApplication, position: Int, timeout: TimeInterval = 90) -> String {
        let deadline = Date().addingTimeInterval(timeout)
        var state = ""
        while Date() < deadline {
            state = readerState(app)
            if state.hasPrefix("\(position)/") && state.contains("|page") { return state }
            kjPause(0.5)
        }
        return state
    }

    /// The press that turns forward: left in a right-to-left issue, right otherwise (the state says which).
    private func forward(_ state: String) -> XCUIRemote.Button { state.contains("|rtl") ? .left : .right }
    private func backward(_ state: String) -> XCUIRemote.Button { state.contains("|rtl") ? .right : .left }

    private func pages(in state: String) -> Int {
        Int(state.split(separator: "/").dropFirst().first?.split(separator: "|").first ?? "") ?? 0
    }

    /// The shelf has answered: a title card, or Continue, which heads it once this device has read
    /// something and can push the language shelves below the first screen (they are lazy, and
    /// focusCard walks down to them).
    private func waitForShelf(_ app: XCUIApplication) {
        let any = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'rr-title-' OR identifier BEGINSWITH 'rr-continue-'")).firstMatch
        XCTAssertTrue(any.waitForExistence(timeout: 90), "The shelf must lay out titles once the feed has answered")
        kjPause(6)   // the covers arrive
    }

    // MARK: - A free title

    func testFreeTitleOpensAndTurnsTwoPagesAndZooms() throws {
        for skin in skins {
            let app = launch(skin: skin)
            waitForShelf(app)
            XCTAssertTrue(app.staticTexts["rrDepth"].exists, "The room states its figures")
            kjScreenshot("rr-\(skin)-01-shelf", app: app)

            let card = try XCTUnwrap(focusCard(app, tagged: "read in full"), "a free title must be on the shelf")
            kjScreenshot("rr-\(skin)-02-shelf-focused", app: app)
            XCTAssertNotNil(openFirstIssue(app, shot: "rr-\(skin)-03-title"), "the title must open to its issues and the first issue to a reader")
            let first = waitForPage(app, position: 1)
            XCTAssertTrue(first.hasPrefix("1/") && first.contains("|page"), "page 1 must show; state: \(first)")
            XCTAssertGreaterThanOrEqual(pages(in: first), 3, "the issue must run to three pages for the turn; state: \(first)")
            kjScreenshot("rr-\(skin)-04-reader-band", app: app)
            kjPause(4)
            kjScreenshot("rr-\(skin)-05-reader-clean", app: app)

            // The press on the side the issue runs to turns the page, twice (left in a right-to-left issue).
            XCUIRemote.shared.press(forward(first))
            let second = waitForPage(app, position: 2)
            XCTAssertTrue(second.hasPrefix("2/") && second.contains("|page"), "forward must turn to page 2; state: \(second)")
            XCUIRemote.shared.press(forward(first))
            let third = waitForPage(app, position: 3)
            XCTAssertTrue(third.hasPrefix("3/") && third.contains("|page"), "forward must turn to page 3; state: \(third)")
            kjPause(3)
            kjScreenshot("rr-\(skin)-06-page-three", app: app)

            // The other side turns back.
            XCUIRemote.shared.press(backward(first))
            XCTAssertTrue(waitForPage(app, position: 2).hasPrefix("2/"), "back must turn to page 2")

            // Select zooms to 2x, the remote moves the page, Select zooms out.
            XCUIRemote.shared.press(.select)
            kjPause(0.6)
            XCTAssertTrue(readerState(app).hasSuffix("|zoom"), "Select must zoom; state: \(readerState(app))")
            XCUIRemote.shared.press(.right)
            kjPause(0.4)
            XCUIRemote.shared.press(.down)
            kjPause(0.6)
            XCTAssertTrue(readerState(app).hasPrefix("2/"), "a press while zoomed moves the page and does not turn it; state: \(readerState(app))")
            kjPause(3)
            kjScreenshot("rr-\(skin)-07-zoomed", app: app)
            XCUIRemote.shared.press(.menu)
            kjPause(0.6)
            XCTAssertFalse(readerState(app).hasSuffix("|zoom"), "Menu must zoom out before it leaves")
            XCTAssertTrue(app.buttons["rrReaderSurface"].exists, "Menu while zoomed stays in the reader")

            // Menu leaves the reader, then the title.
            XCUIRemote.shared.press(.menu)
            XCTAssertTrue(app.staticTexts["rrTitleSummary"].waitForExistence(timeout: 20), "Menu must come back to the title")
            // Apple Books' one action: the page left on is this device's place in the title.
            let read = app.buttons["rrRead"]
            XCTAssertTrue(read.waitForExistence(timeout: 5) && read.label.hasPrefix("Continue") && read.label.hasSuffix("p. 2"),
                          "the title offers Continue at page 2: \(read.label)")
            kjPause(2)
            kjScreenshot("rr-\(skin)-08-title-continue", app: app)
            XCUIRemote.shared.press(.menu)
            XCTAssertTrue(cards(app).firstMatch.waitForExistence(timeout: 20), "Menu must come back to the shelf")
            let slug = card.identifier.replacingOccurrences(of: "rr-title-", with: "")
            let onward = app.buttons["rr-continue-\(slug)"]
            // Continue heads the room, above the row the title was opened from; the page is lazy,
            // so the card exists once focus has walked up to it.
            for _ in 0..<12 where !onward.exists { XCUIRemote.shared.press(.up); kjPause(0.5) }
            XCTAssertTrue(onward.waitForExistence(timeout: 10), "the shelf gains a Continue card for the title")
            XCTAssertTrue(kjFocus(onward, app: app), "the remote reaches Continue")
            kjScreenshot("rr-\(skin)-09-continue-row", app: app)
            XCUIRemote.shared.press(.select)
            let resumed = waitForPage(app, position: 2)
            XCTAssertTrue(resumed.hasPrefix("2/") && resumed.contains("|page"), "Continue opens the reader at page 2 with the page loaded; state: \(resumed)")
            XCUIRemote.shared.press(.menu)
            app.terminate()
        }
    }

    /// Down brings the controls (the band, the page line, the strip of pages), the remote walks the
    /// strip and Select goes to a page; Play/Pause zooms like Select; Menu steps out of the zoom,
    /// then the controls, then the reader, and never traps.
    func testControlsStripAndZoomStepOutWithMenu() throws {
        for skin in skins {
            let app = launch(skin: skin)
            waitForShelf(app)
            _ = try XCTUnwrap(focusCard(app, tagged: "read in full"), "a free title must be on the shelf")
            XCTAssertNotNil(openFirstIssue(app))
            let first = waitForPage(app, position: 1)
            XCTAssertGreaterThanOrEqual(pages(in: first), 3, "the issue must run to three pages; state: \(first)")
            kjPause(4)
            kjScreenshot("rr-\(skin)-tv-page", app: app)

            XCUIRemote.shared.press(.down)
            let strip = app.descendants(matching: .any)["rrStrip"]
            XCTAssertTrue(strip.waitForExistence(timeout: 5), "Down brings the strip of pages")
            XCTAssertTrue(readerState(app).contains("|chrome"), "the reader says its controls are up: \(readerState(app))")
            XCTAssertEqual(app.staticTexts["rrReaderPageLabel"].label, "Page 1 of \(pages(in: first))")
            let one = app.buttons["rrThumb-1"]
            XCTAssertTrue(one.waitForExistence(timeout: 5) && one.hasFocus, "the remote lands on the page being read")
            // The strip runs the way the pages do: forward walks to page 2.
            XCUIRemote.shared.press(forward(first))
            kjPause(0.8)
            XCTAssertTrue(app.buttons["rrThumb-2"].hasFocus, "the remote walks the strip, not the pages")
            XCTAssertTrue(readerState(app).hasPrefix("1/"), "walking the strip turns nothing: \(readerState(app))")
            kjPause(3)
            kjScreenshot("rr-\(skin)-tv-chrome", app: app)
            XCUIRemote.shared.press(.select)
            XCTAssertTrue(waitForPage(app, position: 2).hasPrefix("2/"), "Select on a page in the strip goes to it")
            XCTAssertTrue(strip.waitForNonExistence(timeout: 5), "and puts the controls away")

            // Menu takes the controls away before it leaves.
            XCUIRemote.shared.press(.down)
            XCTAssertTrue(strip.waitForExistence(timeout: 5))
            XCUIRemote.shared.press(.menu)
            XCTAssertTrue(strip.waitForNonExistence(timeout: 5), "Menu puts the controls away")
            XCTAssertTrue(app.buttons["rrReaderSurface"].exists, "and stays in the reader")

            // Play/Pause zooms as Select does; Menu steps out a zoom at a time.
            XCUIRemote.shared.press(.playPause)
            kjPause(0.6)
            XCTAssertTrue(readerState(app).hasSuffix("|zoom"), "Play/Pause zooms: \(readerState(app))")
            XCUIRemote.shared.press(.select)
            kjPause(0.6)
            XCUIRemote.shared.press(.up)
            kjPause(2.5)
            kjScreenshot("rr-\(skin)-tv-zoomed", app: app)
            XCUIRemote.shared.press(.menu)
            kjPause(0.5)
            XCUIRemote.shared.press(.menu)
            kjPause(0.6)
            XCTAssertFalse(readerState(app).hasSuffix("|zoom"), "two Menus come out of two zooms: \(readerState(app))")
            XCTAssertTrue(app.buttons["rrReaderSurface"].exists, "still in the reader")
            XCUIRemote.shared.press(.menu)
            XCTAssertTrue(app.staticTexts["rrTitleSummary"].waitForExistence(timeout: 20), "the next Menu leaves the reader")
            app.terminate()
        }
    }

    // MARK: - The refusals

    func testMembersGateAtPageThree() throws {
        for skin in skins {
            let app = launch(skin: skin)
            waitForShelf(app)
            _ = try XCTUnwrap(focusCard(app, tagged: "Members"), "a members' title must be on the shelf")
            XCTAssertNotNil(openFirstIssue(app))
            let first = waitForPage(app, position: 1)
            XCUIRemote.shared.press(forward(first))
            waitForPage(app, position: 2)
            kjPause(1)
            XCUIRemote.shared.press(forward(first))
            let heading = app.staticTexts["rrGateTitle"]
            XCTAssertTrue(heading.waitForExistence(timeout: 60), "the third page of a paid title is the gate")
            XCTAssertEqual(heading.label, "Membership required")
            let text = app.staticTexts["rrGateText"].label
            XCTAssertTrue(text.hasPrefix("You've read the free preview"), "the gate says it in the site's words: \(text)")
            XCTAssertTrue(text.contains("khajistan.com"), "the gate names the website in plain text, once: \(text)")
            XCTAssertFalse(text.lowercased().contains("scan"), "and promises no code to scan")
            XCTAssertFalse(app.images["rrTitleCode"].exists, "and offers no code")
            kjPause(2)
            kjScreenshot("rr-\(skin)-08-members-gate", app: app)
            // Back goes to the free preview, and forward cannot pass the gate.
            XCUIRemote.shared.press(backward(first))
            XCTAssertTrue(waitForPage(app, position: 2).hasPrefix("2/"), "left from the gate returns to the preview")
            app.terminate()
        }
    }

    func testAccountOpenTitleAsksForSignIn() throws {
        for skin in skins {
            let app = launch(skin: skin)
            waitForShelf(app)
            // The account-open titles are the received print acquisition, which the module index has not filed yet.
            let urdu = app.buttons["rr-tab-unfiled"]
            if urdu.exists, kjFocus(urdu, app: app) {
                XCUIRemote.shared.press(.select)
                kjPause(6)
            }
            guard focusCard(app, tagged: "sign in to read") != nil else {
                print("RRDEBUG tags seen: " + cards(app).allElementsBoundByIndex.map(\.label).joined(separator: " | "))
                kjScreenshot("rr-\(skin)-no-account-open", app: app)
                throw XCTSkip("no account-open title on the shelf today")
            }
            XCTAssertNotNil(openFirstIssue(app))
            let first = waitForPage(app, position: 1)
            // The cover is free, and a declared cover page can be the second leaf; the next one asks for an account.
            let heading = app.staticTexts["rrGateTitle"]
            for _ in 0..<4 where !heading.exists {
                XCUIRemote.shared.press(forward(first))
                _ = heading.waitForExistence(timeout: 12)
            }
            XCTAssertTrue(heading.waitForExistence(timeout: 60), "the page after the cover of an account-open title is the sign-in")
            XCTAssertEqual(heading.label, "Free to read \u{2014} sign in to continue")
            XCTAssertTrue(app.buttons["rrGateSignIn"].exists, "the gate offers Sign in")
            kjPause(2)
            kjScreenshot("rr-\(skin)-09-account-gate", app: app)
            app.terminate()
        }
    }

    func testRightsHeldTitleShowsCoversAndNoPages() throws {
        for skin in skins {
            // Held titles rank last in their rows; the flag brings them to the front (DEBUG only).
            let app = launch(skin: skin, extra: ["-kjrrheldfirst", "YES"])
            waitForShelf(app)
            _ = try XCTUnwrap(focusCard(app, tagged: "Rights pending"), "a rights-held title must be on the shelf")
            XCUIRemote.shared.press(.select)
            XCTAssertTrue(app.staticTexts["rrTitleSummary"].waitForExistence(timeout: 20))
            XCTAssertTrue(app.staticTexts["rrTitleSummary"].label.hasSuffix("preserved, cover only"), "the run is described as preserved: \(app.staticTexts["rrTitleSummary"].label)")
            let note = app.staticTexts["rrRightsNote"]
            XCTAssertTrue(note.waitForExistence(timeout: 20), "the banner says why")
            XCTAssertTrue(note.label.contains("until rights for this material are cleared"), note.label)
            kjPause(5)
            kjScreenshot("rr-\(skin)-10-rights-title", app: app)
            // Select on a cover opens nothing.
            let issue = app.buttons["rr-issue-0"]
            XCTAssertTrue(issue.waitForExistence(timeout: 20))
            XCTAssertTrue(kjFocus(issue, app: app))
            XCUIRemote.shared.press(.select)
            kjPause(2)
            XCTAssertFalse(app.buttons["rrReaderSurface"].exists, "a rights-held issue must not open a reader")
            app.terminate()
        }
    }

    // MARK: - The shelf's shape

    // MARK: - Search and a whole shelf

    /// Apple Books' two ways in, on the remote: a shelf's "Name ›" opens the whole shelf as a grid,
    /// and the search bar over the shelf finds a title by part of its name.
    func testWholeShelfAndSearch() throws {
        for skin in skins {
            let app = launch(skin: skin)
            waitForShelf(app)
            XCTAssertTrue(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'rr-shelf-'")).firstMatch.exists, "each shelf is headed \"Name ›\"")
            // Up from a cover on a shelf lands on its heading, as on the remote.
            XCTAssertTrue(kjFocus(cards(app).firstMatch, app: app), "the remote reaches a cover")
            // From a cover well to the right of the heading, which sits at the left.
            for _ in 0..<3 { XCUIRemote.shared.press(.right); kjPause(0.4) }
            XCUIRemote.shared.press(.up)
            kjPause(0.8)
            let heading = app.buttons.matching(NSPredicate(format: "hasFocus == true")).firstMatch
            XCTAssertTrue(heading.identifier.hasPrefix("rr-shelf-"), "Up from a cover reaches its shelf's heading, not \(heading.identifier)")
            let name = heading.label.components(separatedBy: ",").first ?? ""
            XCUIRemote.shared.press(.select)
            let title = app.staticTexts[name]
            XCTAssertTrue(title.waitForExistence(timeout: 10), "the shelf opens whole, under its name: \(name)")
            kjPause(4)
            kjScreenshot("\(skin)-rr-shelf-grid", app: app)
            let card = cards(app).firstMatch
            XCTAssertTrue(kjFocus(card, app: app), "the grid's covers take the remote")
            let wanted = card.label.components(separatedBy: ",").first ?? ""
            XCUIRemote.shared.press(.menu)
            XCTAssertTrue(title.waitForNonExistence(timeout: 5), "Menu returns to the shelf")

            let field = app.textFields.firstMatch
            XCTAssertTrue(field.waitForExistence(timeout: 5), "the Reading Room has a search bar")
            XCTAssertTrue(kjFocus(field, app: app), "the remote reaches the search bar")
            XCUIRemote.shared.press(.select)
            kjPause(1.5)
            app.typeText(String(wanted.prefix(6)))
            kjPause(1)
            XCUIRemote.shared.press(.menu)
            let count = app.staticTexts["rrSearchCount"]
            XCTAssertTrue(count.waitForExistence(timeout: 10), "the search says what it found")
            XCTAssertFalse(count.label.hasPrefix("No title"), "part of a title's name finds it: \(wanted)")
            kjPause(3)
            kjScreenshot("\(skin)-rr-search", app: app)
            app.terminate()
        }
    }

    func testTabsWhenTheModuleIndexIsThere() throws {
        guard ProcessInfo.processInfo.environment["KJ_FILMS_ORIGIN"] != nil else {
            throw XCTSkip("the module index is behind the site password; set TEST_RUNNER_KJ_FILMS_ORIGIN")
        }
        let app = launch(skin: "day")
        waitForShelf(app)
        XCTAssertTrue(app.buttons["rr-tab-arabic"].exists, "the languages are tabs")
        XCTAssertTrue(app.buttons["rr-tab-urdu"].exists)
        XCTAssertTrue(app.buttons["rr-tab-persian"].exists)
        let depth = app.staticTexts["rrDepth"].label
        XCTAssertTrue(depth.contains("titles") && depth.contains("issues"), depth)
        // The head carries the whole room's figures, which are not any one language's.
        let total = app.staticTexts["rrTotal"].label
        XCTAssertTrue(total.contains("titles") && total.contains("issues") && total.contains("pages"), total)
        XCTAssertNotEqual(total, depth, "the room's total is not the first tab's line")
        // Moving to another language changes the shelf.
        let urdu = app.buttons["rr-tab-urdu"]
        XCTAssertTrue(kjFocus(urdu, app: app))
        XCUIRemote.shared.press(.select)
        kjPause(4)
        XCTAssertNotEqual(app.staticTexts["rrDepth"].label, depth, "another language is another set of figures")
        kjScreenshot("rr-tab-urdu", app: app)
    }
}
