import XCTest

/// Get started (ADR 0111) on the demo's empty host (`-demo-empty`): the first
/// Workspace from a suggested folder, the agent's login, then Start Task.
extension NextTests {
    @MainActor
    func launchEmpty() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-demo-empty"]
        app.launch()
        XCTAssertTrue(app.descendants(matching: .any)["getstarted"].waitForExistence(timeout: 10))
        return app
    }

    @MainActor
    func testGetStartedAddsTheFirstWorkspaceThenStartsATask() throws {
        let app = launchEmpty()
        XCTAssertTrue(app.staticTexts["The host is ready."].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["getstarted.start"].isEnabled, "no Workspace yet")
        let root = app.buttons["getstarted.root.~/Projects"]
        XCTAssertTrue(root.waitForExistence(timeout: 5))
        root.tap()
        XCTAssertTrue(waitFor(app.textFields["getstarted.name"], valueContaining: "Projects"))
        app.buttons["getstarted.add"].tap()
        let added = app.descendants(matching: .any)["getstarted.workspace"]
        XCTAssertTrue(waitFor(added, labelContaining: "Projects · ~/Projects"))
        XCTAssertFalse(app.buttons["getstarted.agent.codex"].isEnabled, "Codex is not installed")
        let start = app.buttons["getstarted.start"]
        scrollTo(start, in: app)
        start.tap()
        XCTAssertTrue(app.textFields["task.title"].waitForExistence(timeout: 10))
    }

    @MainActor
    func testGetStartedLogsTheAgentInInATerminal() throws {
        let app = launchEmpty()
        let login = app.buttons["getstarted.login.claude"]
        scrollTo(login, in: app)
        login.tap()
        let pane = app.descendants(matching: .any)["focus.pane"]
        XCTAssertTrue(pane.waitForExistence(timeout: 10))
        XCTAssertTrue(waitFor(pane, valueContaining: "Select login method"))
    }

    /// The Workspace's agent is picked, not typed; Custom still takes any command.
    @MainActor
    func testTheWorkspacesAgentIsPickedFromTheList() throws {
        let app = launch()
        openWorkspace(app, tab: "ws.tab.agent")
        let picker = app.buttons["agent.picker"]
        XCTAssertTrue(picker.waitForExistence(timeout: 5))
        picker.tap()
        app.buttons["Codex"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["Its Tasks run codex."].waitForExistence(timeout: 5))
        picker.tap()
        app.buttons["Custom"].firstMatch.tap()
        XCTAssertTrue(app.textFields["agent.command"].waitForExistence(timeout: 5))
    }
}
