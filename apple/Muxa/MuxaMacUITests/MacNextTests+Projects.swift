import XCTest

/// The tree of Projects (ADR 0128), against the demo: `Launch` has no Thread,
/// and the Workspace `app` has three without a Project, two of which wait.
extension MacNextTests {
    @MainActor
    func testTheTreeShowsThePickedProjectOrThread() throws {
        let app = launch()
        showProjects(app)
        let project = app.buttons["work.project.none.app"], thread = app.buttons["work.thread.th3"]
        XCTAssertTrue(app.buttons["work.project.Launch"].exists, "a Project without a Thread is listed")
        XCTAssertFalse(app.buttons["work.fold.Launch"].exists, "it has nothing to open")
        XCTAssertTrue(app.buttons["work.thread.th1"].label.contains("Ready for your review"))

        project.click()
        XCTAssertTrue(app.staticTexts["project.title"].waitForExistence(timeout: 5))
        XCTAssertTrue(project.isSelected)
        XCTAssertFalse(thread.isSelected)

        thread.click()
        XCTAssertTrue(app.staticTexts["thread.state"].waitForExistence(timeout: 5))
        XCTAssertTrue(thread.isSelected)
        XCTAssertFalse(project.isSelected)
    }

    /// Closing a Project changes neither the page nor what waits for the user.
    @MainActor
    func testAClosedProjectStaysClosedAndSaysWhoWaits() throws {
        var app = launch()
        showProjects(app)
        app.buttons["work.thread.th3"].click()
        XCTAssertTrue(app.staticTexts["thread.state"].waitForExistence(timeout: 5))
        app.buttons["work.fold.none.app"].click()
        XCTAssertTrue(waitForGone(app.buttons["work.thread.th1"]))
        XCTAssertTrue(app.staticTexts["thread.state"].exists, "the Thread stays open on the right")
        XCTAssertTrue(app.buttons["work.project.none.app"].label.contains("2 need you"))
        XCTAssertTrue(app.buttons["work.project.none.app"].isSelected, "it stands for its picked Thread")

        app.terminate()
        app = launch()
        app.typeKey("t", modifierFlags: [.command, .shift])
        let fold = app.buttons["work.fold.none.app"]
        XCTAssertTrue(fold.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["work.thread.th1"].exists, "kept over a restart")
        fold.click()
        XCTAssertTrue(app.buttons["work.thread.th1"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["project.title"].exists, "opening it picks nothing")
    }

    @MainActor
    func testTheArrowKeysWalkTheTree() throws {
        let app = launch()
        showProjects(app)
        let project = app.buttons["work.project.none.app"], first = app.buttons["work.thread.th2"]
        // Typed at once, without a click: the tree has the keyboard.
        app.typeKey(.downArrow, modifierFlags: [])
        XCTAssertTrue(waitForSelected(app.buttons["work.project.Launch"]))
        app.typeKey(.downArrow, modifierFlags: [])
        XCTAssertTrue(waitForSelected(project))
        app.typeKey(.rightArrow, modifierFlags: [])
        XCTAssertTrue(waitForSelected(first), "→ goes into an open Project")
        app.typeKey(.leftArrow, modifierFlags: [])
        XCTAssertTrue(waitForSelected(project), "← goes back to it")
        app.typeKey(.leftArrow, modifierFlags: [])
        XCTAssertTrue(waitForGone(first), "← closes it")
        app.typeKey(.rightArrow, modifierFlags: [])
        XCTAssertTrue(first.waitForExistence(timeout: 5), "→ opens it")
        XCTAssertTrue(project.isSelected)
    }

    /// Ask the Bot puts the keyboard in the message field, not in the tree.
    @MainActor
    func testAMessageFromTheTreeAsksForItsPlace() throws {
        let app = launch()
        app.buttons["workspacebot.open"].click()
        let field = app.descendants(matching: .any)["work.field"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        app.typeText("Plan the offsite somewhere")
        XCTAssertTrue(waitFor(field, valueContaining: "Plan the offsite somewhere"), "the message field has the keyboard")
        field.typeKey(.return, modifierFlags: [])
        let state = app.staticTexts["filing.state"]
        XCTAssertTrue(state.waitForExistence(timeout: 10))
        let choice = app.buttons["filing.choice.Personal"]
        XCTAssertTrue(choice.waitForExistence(timeout: 10))
        choice.click()
        XCTAssertTrue(app.buttons["work.chat"].waitForExistence(timeout: 10))
        app.buttons["filing.drop"].click()
        XCTAssertTrue(waitForGone(state))
    }

    @MainActor
    func testTheTreeKeepsNewProjectAndTheOtherTerminals() throws {
        let app = launch()
        showProjects(app)
        let any = app.descendants(matching: .any)
        XCTAssertTrue(any["work.newproject"].exists)
        XCTAssertFalse(any["terminal.t4"].exists)
        any["tasks.others"].firstMatch.click()
        XCTAssertTrue(any["terminal.t4"].waitForExistence(timeout: 5))
        any["terminal.t4"].click()
        XCTAssertTrue(any["focus.pane"].waitForExistence(timeout: 10))
    }

    /// A Project without a Thread says that the Bot works on its message, then that the answer waits (ADR 0141).
    @MainActor
    func testAProjectShowsTheBotsAnswerUntilItIsRead() throws {
        let app = launch("-demo-slow-bot")
        showProjects(app)
        let launchRow = app.buttons["work.project.Launch"], other = app.buttons["work.project.none.app"]
        write("What is left to do?", in: launchRow, app)
        other.click()
        XCTAssertTrue(waitFor(launchRow, labelContaining: "Bot working"))
        XCTAssertFalse(other.label.contains("Bot"), "only where the user wrote")
        XCTAssertTrue(waitFor(launchRow, labelContaining: "New reply"))
        launchRow.click()
        XCTAssertTrue(waitFor(app.buttons["project.answer"], labelContaining: "Two letters"))
        let gone = NSPredicate(format: "NOT label CONTAINS 'New reply'")
        XCTAssertEqual(XCTWaiter().wait(for: [expectation(for: gone, evaluatedWith: launchRow)], timeout: 5), .completed)
    }

    /// The Bot's actions of one Project do not show in another one's Chat (ADR 0141).
    @MainActor
    func testAProjectsChatShowsItsOwnActions() throws {
        let app = launch()
        showProjects(app)
        let action = app.descendants(matching: .any)["workspacebot.action.start-task"]
        write("Tidy the login page", in: app.buttons["work.project.none.app"], app)
        app.descendants(matching: .any)["project.chat"].firstMatch.click()
        XCTAssertTrue(action.waitForExistence(timeout: 10))
        app.buttons["work.project.Launch"].click()
        app.descendants(matching: .any)["project.chat"].firstMatch.click()
        XCTAssertTrue(app.descendants(matching: .any)["project.chat.note"].waitForExistence(timeout: 5))
        XCTAssertFalse(action.exists)
    }

    /// Sends `text` from the page of the Project whose row this is.
    @MainActor
    private func write(_ text: String, in row: XCUIElement, _ app: XCUIApplication) {
        row.click()
        let field = app.descendants(matching: .any)["project.field"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.click()
        field.typeText(text)
        app.buttons["project.send"].click()
        XCTAssertTrue(app.buttons["project.answer"].waitForExistence(timeout: 10))
    }

    /// Shows Projects with `app` open: a run that broke off can have left it closed.
    @MainActor
    private func showProjects(_ app: XCUIApplication) {
        app.typeKey("t", modifierFlags: [.command, .shift])
        let fold = app.buttons["work.fold.none.app"]
        XCTAssertTrue(fold.waitForExistence(timeout: 5))
        if fold.value as? String == "closed" { fold.click() }
        XCTAssertTrue(app.buttons["work.thread.th1"].waitForExistence(timeout: 5))
    }

    private func waitForSelected(_ e: XCUIElement) -> Bool {
        let p = NSPredicate(format: "selected == true")
        return XCTWaiter().wait(for: [expectation(for: p, evaluatedWith: e)], timeout: 5) == .completed
    }
}
