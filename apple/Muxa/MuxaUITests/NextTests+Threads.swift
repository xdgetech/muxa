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
        // The new agent still works, so Done asks; Cancel changes nothing.
        markDone(app)
        let force = app.alerts.buttons["thread.done.force"].firstMatch
        XCTAssertTrue(force.waitForExistence(timeout: 10))
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "thread-done-asks"
        shot.lifetime = .keepAlways
        add(shot)
        app.alerts.buttons["Cancel"].firstMatch.tap()
        let state = app.staticTexts["thread.state"]
        XCTAssertTrue(waitFor(state, labelContaining: "Open"))
        markDone(app)
        XCTAssertTrue(force.waitForExistence(timeout: 10))
        force.tap()
        let done = NSPredicate(format: "label CONTAINS 'Done'")
        XCTAssertEqual(XCTWaiter().wait(for: [expectation(for: done, evaluatedWith: state)], timeout: 10), .completed)
    }

    /// A Thread that is ready for review shows it, its outputs, and Approve at the bottom (ADR 0132); the Inbox follows.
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
        XCTAssertTrue(threadField(app).isHittable)
        let file = app.buttons["thread.output.PLAN.md"]
        XCTAssertTrue(file.waitForExistence(timeout: 10))
        scrollTo(file, in: app)
        file.tap()
        let close = app.buttons["output.close"]
        XCTAssertTrue(close.waitForExistence(timeout: 10))
        // The user can also decide while they read.
        XCTAssertTrue(app.buttons["detail.main"].firstMatch.isHittable)
        close.tap()
        XCTAssertTrue(waitForGone(close))
        app.buttons["detail.main"].tap()
        XCTAssertTrue(waitForGone(card))
        XCTAssertFalse(app.staticTexts["thread.waits"].exists)
        // The outputs stay after the Task closed.
        XCTAssertTrue(file.exists)
        show(app, tab: "Inbox", segment: "mode.home")
        XCTAssertFalse(app.descendants(matching: .any)["item.d1"].exists)
    }

    /// ADR 0139: all outputs as one zip, which the share sheet saves to Files.
    @MainActor
    func testDownloadAllOffersTheOutputsAsAZip() throws {
        let app = launch()
        showWork(app)
        openThread("th1", in: app)
        let download = app.buttons["thread.download"]
        XCTAssertTrue(download.waitForExistence(timeout: 10))
        scrollTo(download, in: app)
        download.tap()
        let sheet = app.otherElements["ActivityListView"]
        XCTAssertTrue(sheet.waitForExistence(timeout: 15))
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'fix-login'")).firstMatch.exists)
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "download-share"
        shot.lifetime = .keepAlways
        add(shot)
    }

    @MainActor
    func testChangesAreRequestedInAThread() throws {
        let app = launch()
        showWork(app)
        openThread("th1", in: app)
        let field = threadField(app)
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap()
        field.typeText("Use a 30 s margin")
        XCTAssertEqual(app.staticTexts["thread.to"].label, "To: fix-login")
        XCTAssertFalse(app.buttons["detail.main"].exists, "text and Approve do not mix")
        app.buttons["thread.send"].tap()
        XCTAssertTrue(waitForGone(app.descendants(matching: .any)["thread.wait.d1"]))
    }

    /// Several things wait: each names its Task, and the picked one has the actions.
    @MainActor
    func testAThreadShowsEverythingThatWaits() throws {
        let app = launch()
        showWork(app)
        openThread("th2", in: app)
        let waits = app.staticTexts["thread.waits"]
        XCTAssertTrue(waits.waitForExistence(timeout: 10))
        XCTAssertEqual(waits.label, "3 things wait for you")
        XCTAssertTrue(app.descendants(matching: .any)["thread.asks.t2"].buttons["Allow"].waitForExistence(timeout: 10))
        let failed = app.buttons["thread.wait.d7"]
        scrollTo(failed, in: app)
        failed.tap()
        XCTAssertTrue(app.buttons["detail.retry"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.descendants(matching: .any)["thread.asks.t2"].exists)
        let review = app.buttons["thread.wait.d8"]
        XCTAssertTrue(review.label.contains("docs-audit"), review.label)
        scrollTo(review, in: app)
        review.tap()
        XCTAssertTrue(waitFor(app.buttons["detail.main"], labelContaining: "Approve"))
    }

    /// Chat opens over the Thread and writes to the agent without its terminal.
    @MainActor
    func testAThreadsChatWritesToItsTask() throws {
        let app = launch()
        showWork(app)
        openThread("th1", in: app)
        app.buttons["thread.chat"].tap()
        let field = app.textViews["chat.field"]
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap()
        field.typeText("Keep one timer")
        app.buttons["chat.send"].tap()
        let said = app.staticTexts.matching(NSPredicate(format: "identifier == 'chat.user' AND label CONTAINS 'Keep one timer'"))
        XCTAssertTrue(said.firstMatch.waitForExistence(timeout: 10))
        app.buttons["thread.chat.close"].tap()
        XCTAssertTrue(waitForGone(field))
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
        let shown = review.staticTexts.allElementsBoundByIndex.map(\.label)
        XCTAssertTrue(shown.contains { $0.contains("The refresh runs 60 s early.") }, "a list item: \(shown)")
        XCTAssertTrue(shown.contains { $0.contains("12 passed") }, "a table cell: \(shown)")
        XCTAssertFalse(shown.contains { $0.contains("**") || $0.hasPrefix("## ") || $0.contains("|---") }, "it is Markdown: \(shown)")
        XCTAssertTrue(review.links["PR 42"].exists, "the web link is a link")
        let said = reply.staticTexts.allElementsBoundByIndex.map(\.label)
        XCTAssertTrue(said.contains { $0.contains("network.\nUse a 60 s margin.\nKeep") }, "its lines stay: \(said)")
    }

    /// A long History shows how it began and its newest entries; the rest opens on the spot.
    @MainActor
    func testALongHistoryFolds() throws {
        let app = launch()
        showWork(app)
        openThread("th3", in: app)
        let all = app.buttons["thread.log.showall"]
        scrollTo(all, in: app)
        XCTAssertEqual(all.label, "Show 4 more")
        let hidden = app.staticTexts["Add the rate limit."].firstMatch
        XCTAssertFalse(hidden.exists)
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "history-folded"
        shot.lifetime = .keepAlways
        add(shot)
        all.tap()
        scrollTo(hidden, in: app)
        XCTAssertTrue(hidden.waitForExistence(timeout: 5))
        XCTAssertFalse(all.exists)
        let more = app.buttons["thread.log.more"].firstMatch
        scrollTo(more, in: app)
        more.tap()
        XCTAssertTrue(app.buttons["Show Less"].firstMatch.waitForExistence(timeout: 5))
    }

    /// A Blocked item is answered in its Thread with the agent's own choices; what else waits stays.
    @MainActor
    func testAQuestionIsAnsweredInItsThread() throws {
        let app = launchAsking()
        showWork(app)
        openThread("th2", in: app)
        let item = app.descendants(matching: .any)["thread.wait.d0"]
        XCTAssertTrue(item.waitForExistence(timeout: 10))
        // The choices are at the bottom, where Approve is.
        let asks = app.descendants(matching: .any)["thread.asks.t2"]
        let choice = asks.buttons.matching(NSPredicate(format: "label CONTAINS 'Remove the links'")).firstMatch
        XCTAssertTrue(choice.waitForExistence(timeout: 10))
        choice.tap()
        XCTAssertTrue(waitForGone(item))
        XCTAssertTrue(app.descendants(matching: .any)["thread.wait.d8"].exists)
    }

    /// A plan that waits for approval has its button at the bottom of its Thread.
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

    /// The list says that the Bot works on a Project's message, then that the answer waits (ADR 0141).
    @MainActor
    func testAProjectShowsTheBotsAnswerUntilItIsRead() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-demo-slow-bot"]
        app.launch()
        XCTAssertTrue(app.descendants(matching: .any)["item.d1"].waitForExistence(timeout: 10))
        showWork(app)
        openProject(app, "Launch")
        write("What is left to do?", in: "project", app)
        XCTAssertTrue(app.buttons["project.answer"].waitForExistence(timeout: 10))
        let row = app.buttons["work.project.Launch"]
        // A phone shows the page alone.
        if row.exists, row.isHittable { openProject(app) } else { app.navigationBars.buttons.firstMatch.tap() }
        XCTAssertTrue(waitFor(row, labelContaining: "New reply"))
        XCTAssertFalse(app.buttons["work.project.none.app"].label.contains("New reply"))
        row.tap()
        XCTAssertTrue(waitFor(app.buttons["project.answer"], labelContaining: "Two letters"))
    }

    @MainActor
    private func threadField(_ app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any)["thread.field"].firstMatch
    }

    /// Beside the title on a tablet, in the menu on a phone.
    @MainActor
    private func markDone(_ app: XCUIApplication) {
        if !app.buttons["thread.done"].exists { app.buttons["thread.more"].tap() }
        app.buttons["thread.done"].tap()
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
