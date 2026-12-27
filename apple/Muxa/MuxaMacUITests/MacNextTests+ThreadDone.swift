import XCTest

/// Done closes a Thread's Tasks (ADR 0131), against the demo.
extension MacNextTests {
    @MainActor
    func testADoneThreadAsksBeforeItStopsAnAgent() throws {
        let app = launch()
        app.buttons["mode.work"].click()
        // Its agent waits for an answer, and its worktree has uncommitted changes.
        let thread = app.buttons["work.thread.th2"]
        XCTAssertTrue(thread.waitForExistence(timeout: 10))
        thread.click()
        let done = app.buttons["thread.done"]
        XCTAssertTrue(done.waitForExistence(timeout: 10))
        done.click()
        let force = app.buttons["thread.done.force"]
        XCTAssertTrue(force.waitForExistence(timeout: 10))
        shoot(app, "mac-thread-done-asks")
        app.buttons["dialog.cancel"].click()
        let state = app.staticTexts["thread.state"]
        XCTAssertTrue((state.value as? String ?? state.label).hasSuffix("Open"), "Cancel changes nothing")
        done.click()
        XCTAssertTrue(force.waitForExistence(timeout: 10))
        force.click()
        let isDone = NSPredicate(format: "value ENDSWITH 'Done' OR label ENDSWITH 'Done'")
        XCTAssertEqual(XCTWaiter().wait(for: [expectation(for: isDone, evaluatedWith: state)], timeout: 10), .completed)
        shoot(app, "mac-thread-done")
    }

    private func shoot(_ app: XCUIApplication, _ name: String) {
        let window = app.windows.containing(.any, identifier: "thread.title").firstMatch
        let shot = XCTAttachment(screenshot: window.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }
}
