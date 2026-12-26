import XCTest

/// The Workspace Bot (ADR 0124), against the demo.
extension NextTests {
    @MainActor
    func testAMessageToTheWorkspaceBotStartsATask() throws {
        let app = launch()
        let open = app.buttons["workspacebot.open"]
        XCTAssertTrue(open.waitForExistence(timeout: 10))
        open.tap()
        let field = app.descendants(matching: .any)["workspacebot.field"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText("The login fails after an hour")
        app.buttons["workspacebot.send"].tap()

        // The talk opens with what the user wrote, and the started Task above it.
        let started = app.descendants(matching: .any)["workspacebot.action.start-task"]
        XCTAssertTrue(started.waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["chat.user"].waitForExistence(timeout: 10))
        let close = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'workspacebot.closetask.'")).firstMatch
        XCTAssertTrue(close.exists)
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'workspacebot.open.'")).firstMatch.tap()
        XCTAssertTrue(app.descendants(matching: .any)["focus.pane"].waitForExistence(timeout: 10))
    }

    /// A plan (ADR 0125) waits in the Inbox, and its approval starts the first step.
    @MainActor
    func testAPlanIsApprovedFromTheInbox() throws {
        let app = launch()
        app.buttons["workspacebot.open"].tap()
        let field = app.descendants(matching: .any)["workspacebot.field"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText("Plan the passkey login")
        app.buttons["workspacebot.send"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["workspacebot.action.plan"].waitForExistence(timeout: 10))
        app.buttons["workspacebot.close"].tap()

        let item = app.staticTexts["Approve the plan: Plan the passkey login"].firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 10))
        item.tap()
        XCTAssertTrue(app.buttons["plan.step.change"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.buttons["detail.main"].label, "Approve Plan")
        app.buttons["detail.main"].tap()
        XCTAssertTrue(item.waitForNonExistence(timeout: 10))
    }
}
