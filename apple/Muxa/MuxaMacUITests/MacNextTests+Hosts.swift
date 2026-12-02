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
}
