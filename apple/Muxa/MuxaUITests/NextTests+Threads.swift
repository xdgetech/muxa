import XCTest

/// Threads (ADR 0123), against the demo.
extension NextTests {
    @MainActor
    func testATaskJoinsAThreadAndTheThreadIsMarkedDone() throws {
        let app = launch()
        showTasks(app)
        openThread(of: "terminal.t1", in: app)
        let title = app.staticTexts["thread.title"].label
        app.buttons["thread.newtask"].tap()
        let field = app.textFields["task.title"]
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        XCTAssertTrue(app.descendants(matching: .any)["task.thread"].waitForExistence(timeout: 5))
        field.tap()
        field.typeText("Write the login tests")
        app.buttons["task.start"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["focus.pane"].waitForExistence(timeout: 10))
        leaveTaskOnPhone(app)
        if UIDevice.current.userInterfaceIdiom == .phone {
            let header = app.buttons["Thread \(title)"]
            XCTAssertTrue(header.waitForExistence(timeout: 5), "two Tasks stand under their Thread")
        }
        openThread(of: "terminal.t1", in: app)
        let tasks = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'thread.task.'"))
        XCTAssertEqual(tasks.count, 2)
        app.buttons["thread.done"].tap()
        let done = NSPredicate(format: "label CONTAINS 'Done'")
        let state = app.staticTexts["thread.state"]
        XCTAssertEqual(XCTWaiter().wait(for: [expectation(for: done, evaluatedWith: state)], timeout: 10), .completed)
    }

    @MainActor
    private func openThread(of row: String, in app: XCUIApplication) {
        let row = app.descendants(matching: .any)[row]
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        row.press(forDuration: 1.2)
        let show = app.buttons["Show Thread"]
        XCTAssertTrue(show.waitForExistence(timeout: 5))
        show.tap()
        XCTAssertTrue(app.staticTexts["thread.title"].waitForExistence(timeout: 5))
    }
}
