import XCTest

/// Threads (ADR 0123), against the demo.
extension NextTests {
    @MainActor
    func testATaskJoinsAThreadAndTheThreadIsMarkedDone() throws {
        let app = launch()
        showWork(app)
        openThread("th1", in: app)
        app.buttons["thread.more"].tap()
        app.buttons["thread.newtask"].tap()
        let field = app.textFields["task.title"]
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        XCTAssertTrue(app.descendants(matching: .any)["task.thread"].waitForExistence(timeout: 5))
        field.tap()
        field.typeText("Write the login tests")
        app.buttons["task.start"].tap()
        openStarted(app)
        XCTAssertTrue(app.descendants(matching: .any)["focus.pane"].waitForExistence(timeout: 10))
        // Back returns to the Thread, which now has both Tasks.
        leaveTask(app)
        let tasks = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'thread.task.'"))
        XCTAssertEqual(tasks.count, 2)
        app.buttons["thread.done"].tap()
        let done = NSPredicate(format: "label CONTAINS 'Done'")
        let state = app.staticTexts["thread.state"]
        XCTAssertEqual(XCTWaiter().wait(for: [expectation(for: done, evaluatedWith: state)], timeout: 10), .completed)
    }

    /// Work's own field reaches the Workspace Bot, and its Task shows as a Thread (ADR 0127).
    @MainActor
    func testAMessageInWorkStartsAThread() throws {
        let app = launch()
        showWork(app)
        let field = app.descendants(matching: .any)["work.field"]
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap()
        field.typeText("The login fails after an hour")
        app.buttons["work.send"].tap()
        XCTAssertTrue(app.buttons["work.chat"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["work.thread.th4"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.descendants(matching: .any)["focus.pane"].exists)
    }
}
