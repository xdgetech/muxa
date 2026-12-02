import XCTest

/// Get started (ADR 0109) on Home, against the demo's empty host (`-demo-empty`).
extension MacNextTests {
    @MainActor
    func testGetStartedAddsTheFirstWorkspaceThenStartsATask() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-demo-empty"]
        app.launch()
        XCTAssertTrue(app.descendants(matching: .any)["getstarted"].waitForExistence(timeout: 10))
        let root = app.buttons["getstarted.root.~/Projects"]
        XCTAssertTrue(root.waitForExistence(timeout: 5))
        root.click()
        app.buttons["getstarted.add"].click()
        XCTAssertTrue(app.descendants(matching: .any)["getstarted.workspace"].waitForExistence(timeout: 5))
        app.buttons["getstarted.start"].click()
        XCTAssertTrue(app.textFields["task.title"].waitForExistence(timeout: 10))
    }
}
