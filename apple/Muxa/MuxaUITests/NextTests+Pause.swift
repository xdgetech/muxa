import XCTest

/// Pause and resume a Task (ADR 0104), against the demo: `t10` ships paused.
extension NextTests {
    @MainActor
    func testATaskPausesAndResumesFromItsRowMenu() throws {
        let app = launch()
        showWork(app)
        openThread("th1", in: app)
        let any = app.descendants(matching: .any)
        let row = app.buttons["thread.task.t1"]
        scrollTo(row, in: app)
        row.press(forDuration: 1.2)
        let pause = app.buttons["Pause Task"]
        XCTAssertTrue(pause.waitForExistence(timeout: 5))
        pause.tap()
        XCTAssertTrue(waitFor(row, valueIs: "paused"), "the row stays, marked paused")
        row.press(forDuration: 1.2)
        let resume = app.buttons["Resume Task"]
        XCTAssertTrue(resume.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Pause Task"].exists)
        resume.tap()
        // Resume opens the Task on its new agent.
        let pane = any["focus.pane"]
        XCTAssertTrue(pane.waitForExistence(timeout: 10))
        XCTAssertTrue(waitFor(pane, valueContaining: "Resuming fix-login"))
        leaveTask(app)
        let again = any.matching(NSPredicate(format: "identifier BEGINSWITH 'thread.task.' AND label CONTAINS 'fix-login'"))
            .firstMatch
        XCTAssertTrue(again.waitForExistence(timeout: 5))
        XCTAssertNotEqual(again.identifier, "thread.task.t1", "a new agent, with the same title")
        XCTAssertNotEqual(again.value as? String, "paused")
    }

    @MainActor
    func testAPausedTaskOpensOnItsPausedViewAndResumes() throws {
        let app = launch()
        openTask("t10", in: app)
        let title = app.staticTexts["paused.title"]
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        XCTAssertEqual(title.label, "Wait for the API review")
        app.buttons["paused.resume"].tap()
        let pane = app.descendants(matching: .any)["focus.pane"]
        XCTAssertTrue(pane.waitForExistence(timeout: 10))
        XCTAssertTrue(waitFor(pane, valueContaining: "Resuming Wait for the API review"))
        XCTAssertFalse(app.staticTexts["paused.title"].exists)
    }

    @MainActor
    func testAPausedTaskClosesAfterAsking() throws {
        let app = launch()
        openTask("t10", in: app)
        let close = app.buttons["paused.close"]
        XCTAssertTrue(close.waitForExistence(timeout: 5))
        close.tap()
        let confirm = app.alerts.buttons["closetask.confirm"].firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        confirm.tap()
        XCTAssertTrue(waitForGone(app.staticTexts["paused.title"]))
        leaveTask(app)
        backToProject(app)
        XCTAssertTrue(waitForGone(app.buttons["project.thread.th3"]))
    }

    /// `t2`'s worktree holds work: Close asks again with the host's reason.
    @MainActor
    func testAPausedTaskThatWouldLoseWorkAsksToRemoveAnyway() throws {
        let app = launch()
        showWork(app)
        openThread("th2", in: app)
        let row = app.buttons["thread.task.t2"]
        scrollTo(row, in: app)
        row.press(forDuration: 1.2)
        let pause = app.buttons["Pause Task"]
        XCTAssertTrue(pause.waitForExistence(timeout: 5))
        pause.tap()
        XCTAssertTrue(waitFor(row, valueIs: "paused"))
        row.tap()
        let close = app.buttons["paused.close"]
        XCTAssertTrue(close.waitForExistence(timeout: 5))
        close.tap()
        let confirm = app.alerts.buttons["closetask.confirm"].firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        confirm.tap()
        let force = app.alerts.buttons["closetask.force"].firstMatch
        XCTAssertTrue(force.waitForExistence(timeout: 5))
        let why = app.alerts.staticTexts.containing(NSPredicate(format: "label CONTAINS 'uncommitted changes'"))
        XCTAssertTrue(why.firstMatch.exists, "the host's reason is shown")
        force.tap()
        XCTAssertTrue(waitForGone(app.staticTexts["paused.title"]))
        leaveTask(app)
        backToProject(app)
        XCTAssertTrue(waitForGone(app.buttons["project.thread.th2"]))
    }

    /// A phone's Task screen covers the Projects tab; a tablet keeps its sidebar.
    /// Back from the Task to the Thread it was opened from (ADR 0127).
    func leaveTask(_ app: XCUIApplication) {
        let back = app.buttons[UIDevice.current.userInterfaceIdiom == .phone ? "mode.home" : "focus.back"]
        if back.exists { back.tap() }
        XCTAssertTrue(app.staticTexts["thread.title"].waitForExistence(timeout: 5))
    }

    func waitFor(_ e: XCUIElement, valueIs value: String) -> Bool {
        let p = NSPredicate(format: "value == %@", value)
        return XCTWaiter().wait(for: [expectation(for: p, evaluatedWith: e)], timeout: 10) == .completed
    }
}
