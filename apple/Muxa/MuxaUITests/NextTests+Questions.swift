import XCTest

/// Questions an agent waits on, in Chat (`-demo-asking`): docs-audit (t2) asks one
/// with long options after a long conversation; Codex's fix-login (t1) asks one
/// whose keys muxa has not checked.
extension NextTests {
    @MainActor
    func launchAsking() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-demo-asking"]
        app.launch()
        XCTAssertTrue(app.descendants(matching: .any)["item.d1"].waitForExistence(timeout: 10))
        return app
    }

    @MainActor
    func testALongQuestionsOptionsWrapAndTheChosenOneReachesTheAgent() throws {
        let app = launchAsking()
        app.buttons["needsyou.t2"].tap()
        let pane = app.descendants(matching: .any)["focus.pane"]
        XCTAssertTrue(pane.waitForExistence(timeout: 10))
        app.buttons["focus.chat"].tap()
        let prompt = app.descendants(matching: .any)["chat.prompt"]
        XCTAssertTrue(prompt.waitForExistence(timeout: 10))
        XCTAssertTrue(app.descendants(matching: .any)["chat.prompt.question"].exists)
        let labels = [
            "Point each link at the page's new address on the documentation site",
            "Remove the links and describe the pages in the README",
            "Keep the old links and add redirects on the old site",
        ]
        let buttons = labels.map { app.buttons["chat.option.\($0)"] }
        for b in buttons {
            XCTAssertTrue(b.exists)
            XCTAssertTrue(b.isHittable)
            // One option per row, each inside the card, none over another.
            XCTAssertTrue(prompt.frame.contains(b.frame))
        }
        for (a, b) in zip(buttons, buttons.dropFirst()) {
            XCTAssertLessThanOrEqual(a.frame.maxY, b.frame.minY)
        }
        // The field stays usable under the card.
        XCTAssertTrue(app.textViews["chat.field"].isHittable)
        buttons[1].tap()
        app.buttons["focus.terminal"].tap()
        XCTAssertTrue(waitFor(pane, valueContaining: "(y/n) 2"))
    }

    @MainActor
    func testAQuestionWithoutCheckedKeysSendsTheUserToTheTerminal() throws {
        let app = launchAsking()
        showTasks(app)
        let task = app.descendants(matching: .any)["terminal.t1"]
        XCTAssertTrue(task.waitForExistence(timeout: 5))
        task.tap()
        app.buttons["focus.chat"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["chat.prompt"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Answer it in the Terminal."].exists)
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'chat.option.'")).firstMatch.exists)
        app.buttons["chat.prompt.terminal"].tap()
        XCTAssertTrue(waitForGone(app.descendants(matching: .any)["chat.list"]))
        XCTAssertTrue(app.descendants(matching: .any)["focus.pane"].isHittable)
    }

    @MainActor
    func testChatOpensAtTheLatestReply() throws {
        let app = launchAsking()
        app.buttons["needsyou.t2"].tap()
        app.buttons["focus.chat"].tap()
        let latest = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'old links now return 404'")).firstMatch
        XCTAssertTrue(latest.waitForExistence(timeout: 10))
        XCTAssertTrue(latest.isHittable)
        XCTAssertFalse(app.staticTexts["Audit the docs and fix what is out of date."].isHittable)
    }

    /// A new size for the pane, as when the keyboard or a rotation takes room, sends a
    /// RESIZE and no paint follows. The screen takes the new grid, rather than fitting
    /// its old one into the new room with a smaller font.
    @MainActor
    func testANewPaneSizeChangesTheGridNotTheFont() throws {
        let app = launchAsking()
        app.buttons["needsyou.t2"].tap()
        let pane = app.descendants(matching: .any)["focus.pane"]
        XCTAssertTrue(pane.waitForExistence(timeout: 10))
        let lines = { (pane.value as? String)?.components(separatedBy: "\n").count ?? 0 }
        let tall = lines()
        XCUIDevice.shared.orientation = .landscapeLeft
        defer { XCUIDevice.shared.orientation = .portrait }
        let fewer = NSPredicate { _, _ in lines() < tall }
        wait(for: [expectation(for: fewer, evaluatedWith: pane)], timeout: 5)
    }
}
