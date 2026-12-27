import XCTest

/// Two demo hosts at once (`-demo2`, ADR 0109), as the iOS `NextTests`.
extension MacNextTests {
    @MainActor
    func testTwoHostsShareOneInboxWithTheirMarks() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-demo2"]
        app.launch()
        let any = app.descendants(matching: .any)
        XCTAssertTrue(any["item.d1@1"].waitForExistence(timeout: 10))
        XCTAssertTrue(any["item.d1"].exists, "Demo's item keeps its id")
        XCTAssertTrue(waitFor(any["item.d1@1"], labelContaining: "Studio"), "Studio's item carries its mark")
    }

    /// Studio's `t3` works in `old-site`, which its `workspaces` no longer
    /// lists: the sidebar groups it by its label, not under a loose "Tasks".
    @MainActor
    func testATaskWhoseWorkspaceTheListLacksKeepsItsGroup() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-demo2"]
        app.launch()
        let any = app.descendants(matching: .any)
        XCTAssertTrue(any["needsyou.t2"].waitForExistence(timeout: 10))
        any["needsyou.t2"].click()
        XCTAssertTrue(any["focus.pane"].waitForExistence(timeout: 10))
        XCTAssertTrue(any["workspace.old-site@1"].waitForExistence(timeout: 10))
        XCTAssertTrue(any["terminal.t3@1"].exists)
    }

    /// With Studio's `app` Task `t1@1` open, the sidebar's New Task starts in
    /// `app` on Studio, not on Demo, which has an `app` too.
    @MainActor
    func testNewTaskStartsInTheOpenTasksWorkspaceAndHost() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-demo2"]
        app.launch()
        app.typeKey("f", modifierFlags: [.command, .shift])
        let any = app.descendants(matching: .any)
        let row = any["terminal.t1@1"]
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.click()
        app.buttons["sidebar.newtask"].click()
        let workspace = app.popUpButtons["task.workspace"]
        XCTAssertTrue(workspace.waitForExistence(timeout: 10))
        XCTAssertEqual(workspace.value as? String, "app")
        XCTAssertEqual(app.popUpButtons["task.host"].value as? String, "Studio")
    }

    /// Studio has no Codex: the sheet says why it cannot be picked (ADR 0137).
    @MainActor
    func testStartTaskSaysWhyAnAgentCannotBePicked() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-demo2"]
        app.launch()
        app.descendants(matching: .any)["item.d4"].firstMatch.click()
        app.buttons["detail.maketask"].click()
        let host = app.popUpButtons["task.host"]
        XCTAssertTrue(host.waitForExistence(timeout: 10))
        host.click()
        app.menuItems["Studio"].firstMatch.click()
        let why = app.staticTexts["task.agent.why.codex"]
        XCTAssertTrue(why.waitForExistence(timeout: 10))
        keep(app, "mac-start-task-why")
        app.popUpButtons["task.agent"].click()
        XCTAssertTrue(app.menuItems["Claude Code"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertFalse(app.menuItems["Codex"].exists)
        app.typeKey(.escape, modifierFlags: [])
    }

    /// Bots lists every host's Bots by (Workspace, host), with no Host picker
    /// (ADR 0109, addendum 2); Studio's pr-watch opens on Studio's settings.
    @MainActor
    func testBotsListEveryHostsBots() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-demo2"]
        app.launch()
        let any = app.descendants(matching: .any)
        XCTAssertTrue(any["item.d1@1"].waitForExistence(timeout: 10))
        app.typeKey("b", modifierFlags: .command)
        XCTAssertTrue(any["bot.app.pr-watch"].waitForExistence(timeout: 10))
        XCTAssertTrue(any["bot.app.pr-watch@1"].waitForExistence(timeout: 10), "Studio's pr-watch is its own row")
        XCTAssertTrue(any["bot.site.copy-review@1"].exists)
        XCTAssertTrue(any["routine.link-check@1"].exists, "Studio's Routine without a Bot is in the one section")
        XCTAssertFalse(any["scope.host"].exists, "Bots has no Host picker")
        any["bot.app.pr-watch@1"].click()
        XCTAssertTrue(app.staticTexts["Watches the studio's release PRs"].waitForExistence(timeout: 5))
        app.buttons["bots.new"].click()
        XCTAssertTrue(any["newbot.host"].waitForExistence(timeout: 5))
    }
}
