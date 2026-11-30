import XCTest

/// A drag scrolls an agent that keeps its own history: fix-login (`t1`) runs
/// Codex in the demo, which reports the mouse and draws older lines on a wheel-up press.
extension NextTests {
    @MainActor
    func testADragScrollsAnAgentThatTakesTheMouse() throws {
        let app = launch()
        showTasks(app)
        let agent = app.descendants(matching: .any)["terminal.t1"]
        XCTAssertTrue(agent.waitForExistence(timeout: 5))
        agent.tap()
        let pane = app.descendants(matching: .any)["focus.pane"]
        XCTAssertTrue(pane.waitForExistence(timeout: 10))
        XCTAssertTrue(waitFor(pane, valueContaining: "Reading src/auth/session.ts"))
        pane.swipeDown()
        XCTAssertTrue(waitFor(pane, valueContaining: "Planning the session refresh"))
        pane.swipeUp()
        let back = NSPredicate(format: "NOT (value CONTAINS %@)", "Planning the session refresh")
        XCTAssertEqual(XCTWaiter().wait(for: [expectation(for: back, evaluatedWith: pane)], timeout: 10), .completed)
    }
}
