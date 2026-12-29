import XCTest

/// Threads on the Mac, against the demo.
extension MacNextTests {
    /// A Thread opens on what waits and its outputs, with Approve at the bottom (ADR 0132).
    @MainActor
    func testAReviewIsApprovedInItsThread() throws {
        let app = launch()
        openThread("th2", in: app)
        let waits = app.staticTexts["thread.waits"]
        XCTAssertTrue(waits.waitForExistence(timeout: 10))
        XCTAssertEqual(waits.value as? String ?? waits.label, "3 things wait for you")
        attachScreenshot(app, "thread-waits")
        openThread("th1", in: app)
        XCTAssertTrue(waitFor(app.staticTexts["thread.title"], text: "fix-login"))
        let approve = app.buttons["detail.main"]
        XCTAssertTrue(approve.waitForExistence(timeout: 10))
        XCTAssertTrue(threadField(app).waitForExistence(timeout: 5))
        XCTAssertTrue(threadField(app).isHittable)
        XCTAssertTrue(app.buttons["thread.output.screenshots/login.png"].waitForExistence(timeout: 10))
        // A second row of tiles is made when it scrolls in.
        app.scrollViews.containing(.any, identifier: "thread.title").firstMatch.scroll(byDeltaX: 0, deltaY: -200)
        XCTAssertTrue(app.buttons["thread.link.0"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["thread.changes"].waitForExistence(timeout: 10))
        attachScreenshot(app, "thread-review")
        approve.click()
        XCTAssertTrue(waitForGone(app.staticTexts["thread.waits"]))
        // The Task closed; its outputs still open.
        let plan = app.buttons["thread.output.PLAN.md"]
        XCTAssertTrue(plan.waitForExistence(timeout: 5))
        attachScreenshot(app, "thread-done")
        plan.click()
        XCTAssertTrue(app.staticTexts["output.title"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.descendants(matching: .any)["output.error"].waitForExistence(timeout: 2))
        attachScreenshot(app, "output-markdown")
    }

    /// ADR 0139: all outputs as one zip, in a folder for their Task. A link is not a file.
    @MainActor
    func testDownloadAllSavesTheOutputsInAZip() throws {
        let app = launch()
        openThread("th1", in: app)
        let download = app.buttons["thread.download"]
        XCTAssertTrue(download.waitForExistence(timeout: 10))
        download.click()
        XCTAssertTrue(app.sheets.firstMatch.waitForExistence(timeout: 10))
        attachScreenshot(app, "download-save")
        let zip = try Data(contentsOf: try save(in: app, expecting: "fix-login.zip"))
        for name in ["fix-login/PLAN.md", "fix-login/screenshots/login.png", "fix-login/design/login.html"] {
            XCTAssertNotNil(zip.range(of: Data(name.utf8)), name)
        }
        XCTAssertTrue(download.waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["thread.download.missing"].exists)
        XCTAssertFalse(app.staticTexts["thread.download.error"].exists)
        attachScreenshot(app, "download-done")
        // A Thread without files has nothing to download.
        openThread("th2", in: app)
        XCTAssertTrue(waitForGone(download))
    }

    /// The user looks at an image and asks for a change without leaving it.
    @MainActor
    func testChangesAreRequestedOverAnOutput() throws {
        let app = launch()
        openThread("th1", in: app)
        let shot = app.buttons["thread.output.screenshots/login.png"]
        XCTAssertTrue(shot.waitForExistence(timeout: 10))
        shot.click()
        XCTAssertTrue(app.descendants(matching: .any)["output.image"].firstMatch.waitForExistence(timeout: 10))
        attachScreenshot(app, "output-image")
        app.buttons["output.next"].firstMatch.click()
        XCTAssertTrue(waitFor(app.staticTexts["output.title"], text: "login.html"))
        attachScreenshot(app, "output-html")
        let field = app.descendants(matching: .any)["thread.field"].firstMatch
        field.click()
        field.typeText("Use a 30 s margin")
        let send = app.buttons["thread.send"].firstMatch
        XCTAssertTrue(send.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["detail.main"].exists, "text and Approve do not mix")
        XCTAssertTrue(waitFor(app.staticTexts["thread.to"], text: "To: fix-login"))
        attachScreenshot(app, "output-request-changes")
        send.click()
        XCTAssertTrue(waitForGone(app.staticTexts["output.title"]))
        XCTAssertTrue(waitForGone(app.staticTexts["thread.waits"]))
        // Nothing waits now: the field writes to the Task's agent, whose last reply shows.
        threadField(app).click()
        threadField(app).typeText("Add a test too")
        app.buttons["thread.send"].firstMatch.click()
        XCTAssertTrue(waitFor(threadField(app), text: ""))
        XCTAssertFalse(app.staticTexts["thread.error"].exists)
        attachScreenshot(app, "thread-working")
    }

    /// Chat is a column beside the page, and writes to the agent without its terminal.
    @MainActor
    func testAThreadsChatOpensBesideIt() throws {
        let app = launch()
        openThread("th1", in: app)
        showChat(app)
        let chat = app.descendants(matching: .any)["chat.field"].firstMatch
        XCTAssertTrue(chat.waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["thread.title"].isHittable)
        chat.click()
        chat.typeText("Keep one timer")
        app.buttons["chat.send"].click()
        let said = app.staticTexts.matching(identifier: "chat.user").containing(NSPredicate(format: "value CONTAINS 'Keep one timer'"))
        XCTAssertTrue(said.firstMatch.waitForExistence(timeout: 10))
        attachScreenshot(app, "thread-chat")
        app.buttons["thread.chat.close"].click()
        XCTAssertTrue(waitForGone(chat))
        showChat(app)
    }

    /// Chat stays open, or closed, from Thread to Thread and over a restart.
    @MainActor
    func testChatStaysOpenBesideEveryThread() throws {
        var app = launch()
        openThread("th1", in: app)
        showChat(app)
        let close = app.buttons["thread.chat.close"]
        openThread("th2", in: app)
        XCTAssertTrue(close.waitForExistence(timeout: 5), "open beside the next Thread")
        attachScreenshot(app, "chat-open-th2")
        // Leaving through Open Task does not close it.
        app.buttons["thread.opentask"].click()
        XCTAssertTrue(app.descendants(matching: .any)["focus.pane"].firstMatch.waitForExistence(timeout: 10))
        openThread("th1", in: app)
        XCTAssertTrue(close.waitForExistence(timeout: 5))

        close.click()
        XCTAssertTrue(waitForGone(close))
        openThread("th2", in: app)
        XCTAssertFalse(close.waitForExistence(timeout: 2), "closed beside the next Thread")
        app.terminate()
        app = launch()
        openThread("th1", in: app)
        XCTAssertFalse(app.buttons["thread.chat.close"].waitForExistence(timeout: 2), "and after a restart")
        showChat(app)
    }

    /// A Thread without a running agent has no conversation: its page keeps the whole width.
    @MainActor
    func testAThreadWithoutAnAgentHasNoChat() throws {
        let app = launch()
        openThread("th1", in: app)
        showChat(app)
        openThread("th3", in: app)
        XCTAssertTrue(waitForGone(app.buttons["thread.chat.close"]))
        XCTAssertFalse(app.buttons["thread.chat"].isEnabled)
        attachScreenshot(app, "chat-no-agent")
        openThread("th1", in: app)
        XCTAssertTrue(app.buttons["thread.chat.close"].waitForExistence(timeout: 5))
    }

    @MainActor
    private func threadField(_ app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any)["thread.field"].firstMatch
    }

    private func waitFor(_ e: XCUIElement, text: String) -> Bool {
        let p = NSPredicate(format: "value == %@ OR label == %@", text, text)
        return XCTWaiter().wait(for: [expectation(for: p, evaluatedWith: e)], timeout: 10) == .completed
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

    /// The page keeps its height while it scrolls, folded and with entries open.
    @MainActor
    func testALongHistoryKeepsItsHeightWhileItScrolls() throws {
        let app = launch("-demo-history")
        openThread("th1", in: app)
        // Each look at the page takes seconds with the long Chat beside it.
        let chat = app.buttons["thread.chat.close"]
        if chat.waitForExistence(timeout: 5) { chat.click() }
        let page = app.scrollViews.containing(.any, identifier: "thread.title").firstMatch
        let title = app.staticTexts["thread.title"]
        let rows = app.descendants(matching: .any).matching(identifier: "thread.log.review")
        let all = app.buttons["thread.log.showall"]
        XCTAssertTrue(all.waitForExistence(timeout: 10))
        func height() -> CGFloat { rows.element(boundBy: rows.count - 1).frame.maxY - title.frame.minY }
        func sweep(_ state: String) {
            let before = height()
            for step in [-250.0, -900, 400, -4000, 250, 900, 4000] {
                for _ in 0..<2 { page.scroll(byDeltaX: 0, deltaY: step) }
                XCTAssertEqual(height(), before, accuracy: 2, "\(state), after \(step)")
            }
        }
        sweep("folded")
        XCTAssertEqual(all.label, "Show 20 of 23 more")
        click(all, on: page)
        XCTAssertTrue(app.buttons["Show 3 more"].waitForExistence(timeout: 5))
        XCTAssertEqual(rows.count, 13)
        page.scroll(byDeltaX: 0, deltaY: 4000)
        click(app.buttons["thread.log.more"].firstMatch, on: page)
        let less = app.buttons["Show Less"]
        XCTAssertTrue(less.waitForExistence(timeout: 5))
        page.scroll(byDeltaX: 0, deltaY: 4000)
        sweep("open")
        XCTAssertTrue(less.exists, "it stays open")
    }

    /// A long History shows how it began and its newest entries; the rest opens on the spot.
    @MainActor
    func testALongHistoryFolds() throws {
        let app = launch()
        // Paused, so the list leaves it to the Project's page.
        app.buttons["mode.work"].click()
        let project = app.buttons["work.project.none.app"].firstMatch
        XCTAssertTrue(project.waitForExistence(timeout: 10))
        project.click()
        let row = app.buttons["project.thread.th3"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.click()
        XCTAssertTrue(app.staticTexts["thread.title"].waitForExistence(timeout: 10))
        let page = app.scrollViews.containing(.any, identifier: "thread.title").firstMatch
        let all = app.buttons["thread.log.showall"]
        let hidden = app.staticTexts.matching(NSPredicate(format: "value == 'Add the rate limit.'")).firstMatch
        XCTAssertTrue(all.waitForExistence(timeout: 10))
        XCTAssertEqual(all.label, "Show 4 more")
        XCTAssertFalse(hidden.exists)
        page.scroll(byDeltaX: 0, deltaY: -2000)
        attachScreenshot(app, "history-folded")
        let more = app.buttons["thread.log.more"].firstMatch
        XCTAssertTrue(more.waitForExistence(timeout: 5))
        page.scroll(byDeltaX: 0, deltaY: 2000)
        click(more, on: page)
        XCTAssertTrue(app.buttons["Show Less"].firstMatch.waitForExistence(timeout: 5))
        page.scroll(byDeltaX: 0, deltaY: 2000)
        click(all, on: page)
        XCTAssertTrue(hidden.waitForExistence(timeout: 5))
        XCTAssertFalse(all.exists)
        attachScreenshot(app, "history-open")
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
        let item = app.descendants(matching: .any)["thread.wait.d0"]
        // The choices are at the bottom, where Approve is.
        let asks = app.descendants(matching: .any)["thread.asks.t2"]
        let choice = asks.buttons.matching(NSPredicate(format: "label CONTAINS 'Remove the links'")).firstMatch
        XCTAssertTrue(choice.waitForExistence(timeout: 10))
        attachScreenshot(app, "thread-question")
        choice.click()
        XCTAssertTrue(waitForGone(item))
        XCTAssertTrue(app.descendants(matching: .any)["thread.wait.d8"].exists)
    }

    /// `isHittable` is true for a button below the page's edge too.
    @MainActor
    private func click(_ button: XCUIElement, on page: XCUIElement) {
        let seen = page.frame.insetBy(dx: 0, dy: 30)
        for _ in 0..<60 where !seen.contains(CGPoint(x: button.frame.midX, y: button.frame.midY)) { page.scroll(byDeltaX: 0, deltaY: -100) }
        button.click()
    }

    /// The app remembers whether Chat is open, so a test may start either way.
    @MainActor
    func showChat(_ app: XCUIApplication) {
        let close = app.buttons["thread.chat.close"]
        if !close.waitForExistence(timeout: 2) { app.buttons["thread.chat"].click() }
        XCTAssertTrue(close.waitForExistence(timeout: 5))
    }

    @MainActor
    func openThread(_ id: String, in app: XCUIApplication) {
        app.buttons["mode.work"].click()
        let row = app.buttons["work.thread.\(id)"]
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.click()
        XCTAssertTrue(app.staticTexts["thread.title"].waitForExistence(timeout: 10))
    }

    @MainActor
    func attachScreenshot(_ app: XCUIApplication, _ name: String) {
        let shot = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }
}
