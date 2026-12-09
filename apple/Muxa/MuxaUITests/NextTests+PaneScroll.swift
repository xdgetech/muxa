import UIKit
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

    /// Codex's own copy (Ctrl+O) arrives as OSC 52 and lands on this device's clipboard.
    /// The test runner may not read Muxa's clipboard, so Muxa's Chat field pastes it back.
    @MainActor
    func testCodexsCopyReachesThisDevicesClipboard() throws {
        let app = launch()
        showTasks(app)
        let agent = app.descendants(matching: .any)["terminal.t1"]
        XCTAssertTrue(agent.waitForExistence(timeout: 5))
        agent.tap()
        let pane = app.descendants(matching: .any)["focus.pane"]
        XCTAssertTrue(pane.waitForExistence(timeout: 10))
        XCTAssertTrue(waitFor(pane, valueContaining: "Reading src/auth/session.ts"))
        // A clipboard left from another run must not pass this test.
        UIPasteboard.general.string = "before"
        pane.tap()
        app.typeKey("o", modifierFlags: .control)
        app.buttons["focus.chat"].tap()
        let field = app.textViews["chat.field"]
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap()
        field.typeKey("v", modifierFlags: .command)
        let copied = "The session now refreshes before it expires.\nセッションは期限の前に更新されます。"
        let pasted = NSPredicate(format: "value == %@", copied)
        XCTAssertEqual(XCTWaiter().wait(for: [expectation(for: pasted, evaluatedWith: field)], timeout: 10), .completed,
                       "pasted: \(field.value ?? "nil")")
    }
}
