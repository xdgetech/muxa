import XCTest

/// Subscriptions and Usage in the Settings window (ADR 0103), as the iOS
/// `NextTests+Subscriptions`.
extension MacNextTests {
    @MainActor
    func testAFoundLoginBecomesASubscription() throws {
        let app = launch()
        openSettings(app)
        let row = app.buttons["settings.subscriptions"]
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.click()
        let add = app.buttons["subs.found.add.claude-app"]
        XCTAssertTrue(add.waitForExistence(timeout: 10), "app's env login is offered")
        add.click()
        XCTAssertTrue(app.descendants(matching: .any)["sub.claude-app"].waitForExistence(timeout: 5))
        let personal = app.descendants(matching: .any)["sub.claude-personal"]
        XCTAssertTrue(waitFor(personal, labelContaining: "82% of 5 h"))
    }

    /// ADR 0103 §4, as on iOS.
    @MainActor
    func testUseMakesASubscriptionCurrentForNextTasks() throws {
        let app = launch()
        openWorkspace(app, tab: "ws.tab.agent", name: "Personal")
        let use = app.buttons["ws.subs.use.claude-spare"]
        XCTAssertTrue(use.waitForExistence(timeout: 5))
        XCTAssertTrue(app.descendants(matching: .any)["ws.subs.current.claude-personal"].exists)
        use.click()
        XCTAssertTrue(app.descendants(matching: .any)["ws.subs.current.claude-spare"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["ws.subs.use.claude-personal"].exists, "claude-personal is no longer Current")
        let control = app.checkBoxes["ws.subs.switch"].exists
            ? app.checkBoxes["ws.subs.switch"] : app.switches["ws.subs.switch"]
        XCTAssertTrue(control.waitForExistence(timeout: 5))
        control.click()
        XCTAssertTrue(waitFor(control, valueContaining: "0"))
    }

    @MainActor
    func testUsageShowsEachSubscriptionsLastReport() throws {
        let app = launch()
        openSettings(app)
        let row = app.buttons["settings.usage"]
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.click()
        XCTAssertTrue(app.descendants(matching: .any)["usage.claude-personal"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["82%"].waitForExistence(timeout: 5))
        // Today's tokens: a Task whose agent still runs goes by its name.
        let task = app.descendants(matching: .any)["usage.task.app-fix-login"]
        XCTAssertTrue(task.waitForExistence(timeout: 5))
        // A row's name and value may read as one element.
        let tokens = NSPredicate(format: "label CONTAINS %@", "1.2M in · 84k out · 9.4M cached")
        XCTAssertTrue(app.descendants(matching: .any).matching(tokens).firstMatch.waitForExistence(timeout: 5), "app's tokens today")
        // Its row opens the Task in the main window's Focus.
        task.click()
        XCTAssertTrue(app.descendants(matching: .any)["focus.pane"].waitForExistence(timeout: 10), "fix-login's Task is open")
    }

    /// ADR 0135: the picked agent starts the Task.
    @MainActor
    func testATaskStartsOnThePickedAgent() throws {
        let app = launch()
        app.descendants(matching: .any)["item.d4"].click()
        let make = app.buttons["detail.maketask"]
        XCTAssertTrue(make.waitForExistence(timeout: 5))
        make.click()
        let agent = app.popUpButtons["task.agent"]
        XCTAssertTrue(agent.waitForExistence(timeout: 10))
        XCTAssertEqual(agent.value as? String, "Default (Claude Code)")
        keep(app, "mac-start-task")
        agent.click()
        app.menuItems["Codex"].firstMatch.click()
        XCTAssertTrue(waitFor(agent, valueContaining: "Codex"))
        XCTAssertFalse(app.switches["task.chrome"].exists || app.checkBoxes["task.chrome"].exists)
        keep(app, "mac-start-task-codex")
        app.buttons["task.start"].click()
        XCTAssertTrue(app.buttons["started.open"].waitForExistence(timeout: 10))
        app.buttons["started.open"].click()
        XCTAssertTrue(app.descendants(matching: .any)["focus.pane"].waitForExistence(timeout: 10))
        keep(app, "mac-codex-task")
    }
}
