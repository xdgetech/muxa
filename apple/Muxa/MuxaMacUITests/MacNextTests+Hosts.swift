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

    /// Opening Demo's `t2` (Workspace `app`) lists Demo's Tasks of `app` as
    /// tabs, not Studio's `app` Task `t1@1` too.
    @MainActor
    func testTheTabStripKeepsToTheTasksHost() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-demo2"]
        app.launch()
        let any = app.descendants(matching: .any)
        XCTAssertTrue(any["needsyou.t2"].waitForExistence(timeout: 10))
        any["needsyou.t2"].click()
        XCTAssertTrue(any["tab.t2"].waitForExistence(timeout: 10))
        XCTAssertTrue(any["tab.t1"].exists, "Demo's other app Task is a tab")
        XCTAssertFalse(any["tab.t1@1"].exists, "Studio's app Task is not a tab of Demo's app")
    }
}
