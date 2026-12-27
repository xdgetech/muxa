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
