import XCTest

/// Threads (ADR 0123), against the demo.
extension NextTests {
    @MainActor
    func testATaskJoinsAThreadAndTheThreadIsMarkedDone() throws {
        let app = launch()
        showWork(app)
        openThread("th1", in: app)
        app.buttons["thread.more"].tap()
        app.buttons["thread.newtask"].tap()
        let field = app.textFields["task.title"]
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        XCTAssertTrue(app.descendants(matching: .any)["task.thread"].waitForExistence(timeout: 5))
        field.tap()
        field.typeText("Write the login tests")
        app.buttons["task.start"].tap()
        openStarted(app)
        XCTAssertTrue(app.descendants(matching: .any)["focus.pane"].waitForExistence(timeout: 10))
        // Back returns to the Thread, which now has both Tasks.
        leaveTask(app)
        let tasks = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'thread.task.'"))
        XCTAssertEqual(tasks.count, 2)
        app.buttons["thread.done"].tap()
        let done = NSPredicate(format: "label CONTAINS 'Done'")
        let state = app.staticTexts["thread.state"]
        XCTAssertEqual(XCTWaiter().wait(for: [expectation(for: done, evaluatedWith: state)], timeout: 10), .completed)
    }

    /// A Thread that is ready for review says so and takes the answer (ADR 0122); the Inbox follows.
    @MainActor
    func testAReviewIsApprovedInItsThread() throws {
        let app = launch()
        showWork(app)
        openThread("th1", in: app)
        let card = app.descendants(matching: .any)["thread.wait.d1"]
        XCTAssertTrue(card.waitForExistence(timeout: 10))
        XCTAssertEqual(app.staticTexts["thread.wait.d1.task"].label, "fix-login")
        // Without a scroll.
        XCTAssertTrue(app.buttons["detail.main"].isHittable)
        XCTAssertTrue(app.buttons["detail.requestchanges"].isHittable)
        let file = app.buttons["detail.file.PLAN.md"]
        XCTAssertTrue(file.waitForExistence(timeout: 10))
        scrollTo(file, in: app)
        file.tap()
        let close = app.buttons["detail.reader.done"]
        XCTAssertTrue(close.waitForExistence(timeout: 10))
        close.tap()
        XCTAssertTrue(waitForGone(close))
        app.swipeDown()
        app.buttons["detail.main"].tap()
        XCTAssertTrue(waitForGone(card))
        XCTAssertFalse(app.staticTexts["thread.waits"].exists)
        show(app, tab: "Inbox", segment: "mode.home")
        XCTAssertFalse(app.descendants(matching: .any)["item.d1"].exists)
    }

    @MainActor
    func testChangesAreRequestedInAThread() throws {
        let app = launch()
        showWork(app)
        openThread("th1", in: app)
        let changes = app.buttons["detail.requestchanges"]
        XCTAssertTrue(changes.waitForExistence(timeout: 10))
        changes.tap()
        let field = app.textFields["detail.comment"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.typeText("Use a 30 s margin")
        app.buttons["detail.send"].tap()
        XCTAssertTrue(waitForGone(app.descendants(matching: .any)["thread.wait.d1"]))
    }

    /// Several things wait: each names its Task and keeps its own actions.
    @MainActor
    func testAThreadShowsEverythingThatWaits() throws {
        let app = launch()
        showWork(app)
        openThread("th2", in: app)
        let waits = app.staticTexts["thread.waits"]
        XCTAssertTrue(waits.waitForExistence(timeout: 10))
        XCTAssertEqual(waits.label, "3 things wait for you")
        let failed = app.descendants(matching: .any)["thread.wait.d7"]
        XCTAssertTrue(failed.buttons["detail.retry"].exists)
        XCTAssertTrue(app.descendants(matching: .any)["thread.wait.d8"].buttons["detail.requestchanges"].exists)
        XCTAssertEqual(app.staticTexts["thread.wait.d8.task"].label, "docs-audit")
        XCTAssertTrue(app.descendants(matching: .any)["thread.asks.t2"].buttons["Allow"].waitForExistence(timeout: 10))
    }

    /// What was said shows as Markdown, and a line break the user typed stays.
    @MainActor
    func testAThreadsHistoryShowsMarkdown() throws {
        let app = launch()
        showWork(app)
        openThread("th1", in: app)
        let review = app.descendants(matching: .any)["thread.log.review"].firstMatch
        let reply = app.descendants(matching: .any)["thread.log.reply"].firstMatch
        scrollTo(review, in: app)
        XCTAssertTrue(review.waitForExistence(timeout: 10))
        let shown = review.staticTexts.allElementsBoundByIndex.map { $0.value as? String ?? $0.label }
        XCTAssertTrue(shown.contains { $0.contains("The refresh runs 60 s early.") }, "a list item: \(shown)")
        XCTAssertTrue(shown.contains { $0.contains("12 passed") }, "a table cell: \(shown)")
        XCTAssertFalse(shown.contains { $0.contains("**") || $0.hasPrefix("## ") || $0.contains("|---") }, "it is Markdown: \(shown)")
        XCTAssertTrue(review.links["PR 42"].exists, "the web link is a link")
        let said = reply.staticTexts.allElementsBoundByIndex.map { $0.value as? String ?? $0.label }
        XCTAssertTrue(said.contains { $0.contains("network.\nUse a 60 s margin.\nKeep") }, "its lines stay: \(said)")
    }

    /// A Blocked item is answered in its Thread with the agent's own choices; what else waits stays.
    @MainActor
    func testAQuestionIsAnsweredInItsThread() throws {
        let app = launchAsking()
        showWork(app)
        openThread("th2", in: app)
        let asks = app.descendants(matching: .any)["thread.wait.d0"]
        XCTAssertTrue(asks.waitForExistence(timeout: 10))
        let choice = asks.buttons.matching(NSPredicate(format: "label CONTAINS 'Remove the links'")).firstMatch
        XCTAssertTrue(choice.waitForExistence(timeout: 10))
        choice.tap()
        XCTAssertTrue(waitForGone(asks))
        XCTAssertTrue(app.descendants(matching: .any)["thread.wait.d8"].exists)
    }

    /// A plan that waits for approval has its button at the top of its Thread.
    @MainActor
    func testAPlanIsApprovedInItsThread() throws {
        let app = launch()
        showWork(app)
        write("Plan the passkey login", in: "work", app)
        XCTAssertTrue(waitFor(app.staticTexts["filing.state"], labelContaining: "Sent to app"))
        openThread("th4", in: app)
        XCTAssertTrue(waitFor(app.buttons["detail.main"], labelContaining: "Approve Plan"))
        XCTAssertTrue(app.buttons["detail.main"].isHittable)
        app.buttons["detail.main"].tap()
        XCTAssertTrue(waitForGone(app.staticTexts["thread.waits"]))
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'thread.task.'")).firstMatch.waitForExistence(timeout: 10))
    }

    /// A message without a Workspace says where it went (ADR 0128), and its Task shows as a Thread there.
    @MainActor
    func testAMessageWithoutAPlaceStartsAThread() throws {
        let app = launch()
        showWork(app)
        write("The login fails after an hour", in: "work", app)
        XCTAssertTrue(waitFor(app.staticTexts["filing.state"], labelContaining: "Sent to app"))
        XCTAssertFalse(app.descendants(matching: .any)["focus.pane"].exists)
        openProject(app)
        XCTAssertTrue(app.buttons["project.thread.th4"].waitForExistence(timeout: 10))
    }

    /// The host is not sure of the place, so the user picks one.
    @MainActor
    func testAMessageAsksForItsPlace() throws {
        let app = launch()
        showWork(app)
        write("Plan the offsite somewhere", in: "work", app)
        let state = app.staticTexts["filing.state"]
        XCTAssertTrue(waitFor(state, labelContaining: "Where does this belong?"))
        app.buttons["filing.choice.Personal"].tap()
        XCTAssertTrue(waitFor(state, labelContaining: "Sent to Personal"))
        app.buttons["filing.drop"].tap()
        XCTAssertTrue(waitForGone(state))
    }

    /// A Project's page shows the Bot's answer, which leads to its chat.
    @MainActor
    func testAProjectsPageShowsTheAnswerToItsMessage() throws {
        let app = launch()
        showWork(app)
        openProject(app)
        write("The login fails after an hour", in: "project", app)
        let answer = app.buttons["project.answer"]
        XCTAssertTrue(answer.waitForExistence(timeout: 10))
        XCTAssertTrue(waitFor(answer, labelContaining: "I started a Task for this"))
        answer.tap()
        XCTAssertTrue(app.descendants(matching: .any)["project.chat.note"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["chat.user"].waitForExistence(timeout: 10))
    }

    /// Sends `text` with the message field named `part`.
    func write(_ text: String, in part: String, _ app: XCUIApplication) {
        let field = app.descendants(matching: .any)["\(part).field"]
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap()
        field.typeText(text)
        app.buttons["\(part).send"].tap()
    }
}
