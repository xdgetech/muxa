import XCTest

/// The wheel scrolls an agent that keeps its own history: fix-login (`t1`) runs
/// Codex in the demo, which reports the mouse and draws older lines on a wheel-up press.
extension MacNextTests {
    @MainActor
    func testTheWheelScrollsAnAgentThatTakesTheMouse() throws {
        let app = launch()
        app.typeKey("p", modifierFlags: .command)
        let field = app.textFields["goto.field"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.typeText("fix\r")
        let pane = app.descendants(matching: .any)["focus.pane"]
        XCTAssertTrue(pane.waitForExistence(timeout: 10))
        XCTAssertTrue(waitFor(pane, valueContaining: "Reading src/auth/session.ts"))
        pane.scroll(byDeltaX: 0, deltaY: 5)
        XCTAssertTrue(waitFor(pane, valueContaining: "Planning the session refresh"))
    }
}
