import XCTest

/// Threads on the Mac, against the demo.
extension MacNextTests {
    /// A Thread that waits has the actions of its Inbox items first on its page.
    @MainActor
    func testAReviewIsApprovedInItsThread() throws {
        let app = launch()
        openThread("th2", in: app)
        let waits = app.staticTexts["thread.waits"]
        XCTAssertTrue(waits.waitForExistence(timeout: 10))
        XCTAssertEqual(waits.value as? String ?? waits.label, "3 things wait for you")
        attachScreenshot(app, "thread-waits")
        openThread("th1", in: app)
        let approve = app.buttons["detail.main"]
        XCTAssertTrue(approve.waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["detail.requestchanges"].isHittable)
        XCTAssertTrue(app.buttons["detail.file.PLAN.md"].waitForExistence(timeout: 10))
        attachScreenshot(app, "thread-review")
        approve.click()
        XCTAssertTrue(waitForGone(app.staticTexts["thread.waits"]))
    }

    /// What was said shows as Markdown, and a line break the user typed stays.
    @MainActor
    func testAThreadsHistoryShowsMarkdown() throws {
        let app = launch()
        openThread("th1", in: app)
        let review = app.descendants(matching: .any)["thread.log.review"].firstMatch
        let reply = app.descendants(matching: .any)["thread.log.reply"].firstMatch
        XCTAssertTrue(app.staticTexts["thread.title"].exists)
        app.scrollViews.containing(.any, identifier: "thread.title").firstMatch.scroll(byDeltaX: 0, deltaY: -2000)
        XCTAssertTrue(review.waitForExistence(timeout: 10))
        attachScreenshot(app, "thread-history")
        let shown = review.staticTexts.allElementsBoundByIndex.map { $0.value as? String ?? $0.label }
        XCTAssertTrue(shown.contains { $0.contains("The refresh runs 60 s early.") }, "a list item: \(shown)")
        XCTAssertTrue(shown.contains { $0.contains("12 passed") }, "a table cell: \(shown)")
        XCTAssertFalse(shown.contains { $0.contains("**") || $0.hasPrefix("## ") || $0.contains("|---") }, "it is Markdown: \(shown)")
        XCTAssertTrue(review.links["PR 42"].exists, "the web link is a link")
        let said = reply.staticTexts.allElementsBoundByIndex.map { $0.value as? String ?? $0.label }
        XCTAssertTrue(said.contains { $0.contains("network.\nUse a 60 s margin.\nKeep") }, "its lines stay: \(said)")
    }

    @MainActor
    func testAPlansGoalShowsMarkdown() throws {
        let app = launch()
        app.buttons["mode.work"].click()
        let field = app.descendants(matching: .any)["work.field"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.click()
        field.typeText("Plan the passkey login")
        app.buttons["work.send"].click()
        openThread("th4", in: app)
        let step = app.buttons["plan.step.tests"]
        XCTAssertTrue(step.waitForExistence(timeout: 10))
        step.click()
        let goal = app.descendants(matching: .any)["plan.goal.tests"].firstMatch
        XCTAssertTrue(goal.waitForExistence(timeout: 5))
        attachScreenshot(app, "thread-plan")
        let shown = goal.staticTexts.allElementsBoundByIndex.map { $0.value as? String ?? $0.label }
        XCTAssertTrue(shown.contains { $0.contains("the happy path") }, "a list item: \(shown)")
        XCTAssertFalse(shown.contains { $0.contains("**") || $0.hasPrefix("- ") }, "the goal is Markdown: \(shown)")
    }

    /// A Blocked item is answered in its Thread with the agent's own choices.
    @MainActor
    func testAQuestionIsAnsweredInItsThread() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-demo-asking"]
        app.launch()
        openThread("th2", in: app)
        let asks = app.descendants(matching: .any)["thread.wait.d0"]
        let choice = asks.buttons.matching(NSPredicate(format: "label CONTAINS 'Remove the links'")).firstMatch
        XCTAssertTrue(choice.waitForExistence(timeout: 10))
        choice.click()
        XCTAssertTrue(waitForGone(asks))
        XCTAssertTrue(app.descendants(matching: .any)["thread.wait.d8"].exists)
    }

    @MainActor
    private func openThread(_ id: String, in app: XCUIApplication) {
        app.buttons["mode.work"].click()
        let row = app.buttons["work.thread.\(id)"]
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.click()
        XCTAssertTrue(app.staticTexts["thread.title"].waitForExistence(timeout: 10))
    }

    @MainActor
    private func attachScreenshot(_ app: XCUIApplication, _ name: String) {
        let shot = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }
}
