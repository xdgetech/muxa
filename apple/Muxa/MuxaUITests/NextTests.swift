import XCTest

/// The app against its in-app v2 demo server (`-demo`).
final class NextTests: XCTestCase {
    override class func setUp() {
        super.setUp()
        AnimationIdle.bound
    }

    override func setUp() {
        super.setUp()
        XCUIDevice.shared.orientation = .portrait
    }

    @MainActor
    func launch() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-demo"]
        app.launch()
        XCTAssertTrue(app.descendants(matching: .any)["item.d1"].waitForExistence(timeout: 10))
        return app
    }

    @MainActor
    func testHomeShowsTheInboxAndWhoNeedsYou() throws {
        let app = launch()
        for id in ["d1", "d2", "d3", "d4", "d5", "d6"] {
            XCTAssertTrue(app.descendants(matching: .any)["item.\(id)"].exists, id)
        }
        XCTAssertTrue(app.buttons["needsyou.t2"].exists)
    }

    @MainActor
    func testACaptureShowsItsFieldsAndGoesOnTop() throws {
        let app = launch()
        let field = app.textFields["capture.field"]
        field.tap()
        field.typeText("reply Sam about the launch #personal due today")
        XCTAssertTrue(app.buttons["#Personal, remove"].waitForExistence(timeout: 5))
        app.buttons["capture.add"].tap()
        let top = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'item.'")).firstMatch
        XCTAssertTrue(waitFor(top, labelContaining: "Sam about the launch"))
        XCTAssertTrue(top.label.contains("Reply"))
    }

    @MainActor
    func testApproveClosesTheReviewsTask() throws {
        let app = launch()
        app.descendants(matching: .any)["item.d1"].tap()
        XCTAssertTrue(app.staticTexts["detail.title"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["detail.title"].label, "Review fix-login")
        app.buttons["detail.main"].tap()
        XCTAssertTrue(waitForGone(app.descendants(matching: .any)["item.d1"]))
        // The demo closes the Task's agent, t1.
        backToList(app)
        showWork(app)
        XCTAssertTrue(app.buttons["work.thread.th2"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["work.thread.th1"].exists)
    }

    @MainActor
    func testAnItemsNoteShowsAsMarkdown() throws {
        let app = launch()
        app.descendants(matching: .any)["item.d3"].tap()
        let note = app.descendants(matching: .any)["detail.note"].firstMatch
        XCTAssertTrue(note.waitForExistence(timeout: 5))
        let shown = note.staticTexts.allElementsBoundByIndex.map(\.label)
        XCTAssertTrue(shown.contains { $0.contains("pgvector") }, "a list item: \(shown)")
        XCTAssertFalse(shown.contains { $0.hasPrefix("- ") || $0.contains("**") || $0.contains("`") },
                       "the note is Markdown: \(shown)")
        XCTAssertTrue(note.links["release notes"].exists, "the web link is a link")
    }

    @MainActor
    func testAnItemsNoteOpensAsOneSelectableText() throws {
        let app = launch()
        app.descendants(matching: .any)["item.d3"].tap()
        let select = app.buttons["detail.note.select"]
        XCTAssertTrue(select.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["detail.note.copy"].exists)
        select.tap()
        XCTAssertTrue(app.buttons["select.done"].waitForExistence(timeout: 5), "the sheet opens")
        let text = app.textViews["select.text"]
        XCTAssertTrue(text.waitForExistence(timeout: 5))
        let shown = text.value as? String ?? ""
        XCTAssertTrue(shown.contains("pgvector 0.8\n- postgis 3.5"), "every line in one text: \(shown)")
        XCTAssertFalse(shown.contains("`") || shown.contains("**"), "inline Markdown is styled: \(shown)")
        app.buttons["select.done"].tap()
        XCTAssertTrue(waitForGone(text))
    }

    @MainActor
    func testMakeItATaskStartsATaskFromAReadItem() throws {
        let app = launch()
        app.descendants(matching: .any)["item.d4"].tap()
        let make = app.buttons["detail.maketask"]
        XCTAssertTrue(make.waitForExistence(timeout: 5))
        make.tap()
        let title = app.textFields["task.title"]
        XCTAssertTrue(title.waitForExistence(timeout: 10))
        XCTAssertEqual(title.value as? String, "Weekly dependency digest")
        app.buttons["task.start"].tap()
        openStarted(app)
        let pane = app.descendants(matching: .any)["focus.pane"]
        XCTAssertTrue(pane.waitForExistence(timeout: 10))
        XCTAssertTrue(waitFor(pane, valueContaining: "Starting the agent for Weekly dependency digest"))
    }

    @MainActor
    func testResumeTaskStartsAV1TaskWhereItWorked() throws {
        let app = launch()
        let item = app.descendants(matching: .any)["item.d9"]
        scrollInbox(to: item, in: app)
        item.tap()
        let resume = app.buttons["detail.resumetask"]
        XCTAssertTrue(resume.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["detail.starttask"].exists)
        resume.tap()
        let pane = app.descendants(matching: .any)["focus.pane"]
        XCTAssertTrue(pane.waitForExistence(timeout: 10))
        XCTAssertTrue(waitFor(pane, valueContaining: "Starting the agent for Tidy the release notes"))
        app.buttons["focus.inbox"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["item.d1"].waitForExistence(timeout: 5))
        XCTAssertTrue(waitForGone(app.descendants(matching: .any)["item.d9"]))
    }

    @MainActor
    func testOtherTerminalsStayClosedUntilOpened() throws {
        let app = launch()
        showWork(app)
        let any = app.descendants(matching: .any)
        XCTAssertTrue(app.buttons["work.thread.th1"].waitForExistence(timeout: 5))
        let others = app.buttons["tasks.others"]
        XCTAssertTrue(others.exists)
        for id in ["t3", "t4", "t5"] { XCTAssertFalse(any["terminal.\(id)"].exists, id) }
        others.tap()
        XCTAssertTrue(any["terminal.t4"].waitForExistence(timeout: 5))
        // No name and no labels: the id, said as a terminal.
        XCTAssertTrue(any["terminal.t4"].label.contains("Terminal t4"))
        XCTAssertTrue(any["terminal.t5"].label.contains("dependency-digest run"))
        XCTAssertTrue(any["terminal.t3"].exists)
    }

    @MainActor
    func testRequestChangesTypesTheCommentIntoTheAgent() throws {
        let app = launch()
        app.descendants(matching: .any)["item.d1"].tap()
        XCTAssertTrue(app.staticTexts["detail.title"].waitForExistence(timeout: 5))
        app.typeKey("r", modifierFlags: .command)
        let comment = app.textFields["detail.comment"]
        XCTAssertTrue(comment.waitForExistence(timeout: 5))
        comment.tap()
        comment.typeText("Use a 30 s margin")
        app.buttons["detail.send"].tap()
        XCTAssertTrue(waitForGone(app.descendants(matching: .any)["item.d1"]))
        backToList(app)
        openTask("t1", in: app)
        let pane = app.descendants(matching: .any)["focus.pane"]
        XCTAssertTrue(pane.waitForExistence(timeout: 10))
        XCTAssertTrue(waitFor(pane, valueContaining: "Use a 30 s margin"))
    }

    @MainActor
    func testRetryRunsTheFailedRoutineAgain() throws {
        let app = launch()
        let item = app.descendants(matching: .any)["item.d5"]
        scrollInbox(to: item, in: app)
        item.tap()
        let retry = app.buttons["detail.retry"]
        XCTAssertTrue(retry.waitForExistence(timeout: 5))
        retry.tap()
        XCTAssertTrue(waitForGone(app.descendants(matching: .any)["item.d5"]))
        backToList(app)
        showRoutines(app)
        let row = app.descendants(matching: .any)["routine.nightly-backup"]
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        row.tap()
        XCTAssertTrue(app.staticTexts["Running since"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testATaskStartsFromTheSheetWithItsLoop() throws {
        let app = launch()
        openNewTask(app)
        let title = app.textFields["task.title"]
        XCTAssertTrue(title.waitForExistence(timeout: 10))
        title.tap()
        title.typeText("Write the session tests")
        // The demo's Workspaces run Claude Code, so Claude in Chrome is offered.
        let chrome = app.switches["task.chrome"]
        XCTAssertTrue(chrome.waitForExistence(timeout: 5))
        turnOn(chrome)
        let loop = app.switches["task.loop"]
        XCTAssertTrue(loop.waitForExistence(timeout: 5))
        turnOn(loop)
        XCTAssertTrue(app.descendants(matching: .any)["task.check"].waitForExistence(timeout: 5))
        app.buttons["task.start"].tap()
        openStarted(app)
        let pane = app.descendants(matching: .any)["focus.pane"]
        XCTAssertTrue(pane.waitForExistence(timeout: 10))
        XCTAssertTrue(waitFor(pane, valueContaining: "Starting the agent for Write the session tests"))
        XCTAssertTrue(app.buttons["Loop 0/3"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testAReaderLinkOpensTheLinkedDocument() throws {
        let app = launch()
        app.buttons["needsyou.t2"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["focus.pane"].waitForExistence(timeout: 10))
        app.buttons["focus.reader"].tap()
        let plan = app.descendants(matching: .any)["reader.file.PLAN.md"]
        XCTAssertTrue(plan.waitForExistence(timeout: 10))
        plan.tap()
        let link = app.webViews["reader"].links.firstMatch
        XCTAssertTrue(link.waitForExistence(timeout: 10))
        link.tap()
        XCTAssertTrue(waitFor(app.staticTexts["reader.title"], labelContaining: "TASK.md"))
        XCTAssertTrue(app.webViews["reader"].staticTexts["fix-login"].waitForExistence(timeout: 10))
    }

    @MainActor
    func testARoutineRunsNow() throws {
        let app = launch()
        showRoutines(app)
        let row = app.descendants(matching: .any)["routine.release-notes"]
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        row.tap()
        let run = app.buttons["routine.run"]
        XCTAssertTrue(run.waitForExistence(timeout: 5))
        run.tap()
        // The detail (on a phone it covers the list) shows the run started.
        let started = NSPredicate(format: "isEnabled == false")
        XCTAssertEqual(XCTWaiter().wait(for: [expectation(for: started, evaluatedWith: run)], timeout: 10), .completed)
        XCTAssertTrue(app.staticTexts["Running since"].exists)
    }

    @MainActor
    func testNeedsYouOpensTheWaitingAgentInFocus() throws {
        let app = launch()
        app.buttons["needsyou.t2"].tap()
        let pane = app.descendants(matching: .any)["focus.pane"]
        XCTAssertTrue(pane.waitForExistence(timeout: 10))
        XCTAssertTrue(waitFor(pane, valueContaining: "Allow edits to README.md"))
    }

    @MainActor
    func testATasksShellIsListedWithItAndPicked() throws {
        let app = launch()
        openTask("t1", in: app)
        let any = app.descendants(matching: .any)
        let shell = app.buttons["task.terminal.t6"]
        XCTAssertTrue(shell.waitForExistence(timeout: 10))
        shell.tap()
        let pane = any["focus.pane"]
        XCTAssertTrue(waitFor(pane, valueContaining: "app-fix-login $"))
        app.buttons["task.terminal.t1"].tap()
        XCTAssertTrue(waitFor(pane, valueContaining: "session now refreshes"))
    }

    @MainActor
    func testTypingInFocusReachesTheTerminal() throws {
        let app = launch()
        showWork(app)
        app.buttons["tasks.others"].tap()
        let shell = app.descendants(matching: .any)["terminal.t3"]
        XCTAssertTrue(shell.waitForExistence(timeout: 5))
        shell.tap()
        let pane = app.descendants(matching: .any)["focus.pane"]
        XCTAssertTrue(pane.waitForExistence(timeout: 10))
        XCTAssertTrue(waitFor(pane, valueContaining: "$"))
        pane.tap()
        pane.typeText("echo hi\nnext line")
        XCTAssertTrue(waitFor(pane, valueContaining: "echo hi\nnext line"))
        // The Inbox panel opens beside the terminal.
        app.buttons["focus.inbox"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["item.d1"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testTheReaderShowsATasksPlanAndChanges() throws {
        let app = launch()
        app.buttons["needsyou.t2"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["focus.pane"].waitForExistence(timeout: 10))
        app.buttons["focus.reader"].tap()
        let plan = app.descendants(matching: .any)["reader.file.PLAN.md"]
        XCTAssertTrue(plan.waitForExistence(timeout: 10))
        plan.tap()
        XCTAssertTrue(app.webViews["reader"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.webViews["reader"].staticTexts["Plan"].waitForExistence(timeout: 10))
        app.buttons["reader.back"].tap()
        // A file git ignores is listed, marked as not in git.
        let report = app.descendants(matching: .any)["reader.file.output/qa/report.md"]
        XCTAssertTrue(report.waitForExistence(timeout: 10))
        XCTAssertTrue(app.descendants(matching: .any)["reader.ignored.output/qa/report.md"].exists)
        report.tap()
        XCTAssertTrue(app.webViews["reader"].staticTexts["QA report"].waitForExistence(timeout: 10))
        app.buttons["reader.back"].tap()
        app.segmentedControls["reader.kind"].buttons["Changes"].tap()
        let change = app.descendants(matching: .any)["reader.file.src/auth/session.ts"]
        XCTAssertTrue(change.waitForExistence(timeout: 10))
        change.tap()
        XCTAssertTrue(app.webViews["reader"].waitForExistence(timeout: 10))
    }

    @MainActor
    func testTheReaderStepsThroughItsImages() throws {
        let app = launch()
        app.buttons["needsyou.t2"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["focus.pane"].waitForExistence(timeout: 10))
        app.buttons["focus.reader"].tap()
        let kind = app.segmentedControls["reader.kind"]
        XCTAssertTrue(kind.waitForExistence(timeout: 10))
        kind.buttons["Images"].tap()
        let folder = app.descendants(matching: .any)["reader.folder.screenshots"]
        XCTAssertTrue(folder.waitForExistence(timeout: 10))
        let first = app.descendants(matching: .any)["reader.file.screenshots/login.png"]
        // Folders start closed.
        XCTAssertFalse(first.exists)
        folder.firstMatch.tap()
        XCTAssertTrue(first.waitForExistence(timeout: 10))
        first.tap()
        let title = app.staticTexts["reader.title"]
        XCTAssertTrue(waitFor(title, labelContaining: "login.png"))
        XCTAssertFalse(app.buttons["reader.previous"].isEnabled)
        app.buttons["reader.next"].tap()
        XCTAssertTrue(waitFor(title, labelContaining: "session.png"))
        XCTAssertFalse(app.buttons["reader.next"].isEnabled)
        app.buttons["reader.previous"].tap()
        XCTAssertTrue(waitFor(title, labelContaining: "login.png"))
        // Back still leads to the list, not through each image seen.
        app.buttons["reader.back"].tap()
        XCTAssertTrue(first.waitForExistence(timeout: 5))
    }

    @MainActor
    func testATasksLoopStartsAndStops() throws {
        let app = launch()
        app.buttons["needsyou.t2"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["focus.pane"].waitForExistence(timeout: 10))
        app.buttons["focus.loop"].tap()
        let start = app.buttons["loop.start"]
        XCTAssertTrue(start.waitForExistence(timeout: 5))
        start.tap()
        XCTAssertTrue(waitForGone(start))
        XCTAssertTrue(app.buttons["Loop 0/3"].waitForExistence(timeout: 5))
        app.buttons["focus.loop"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["loop.now"].firstMatch.waitForExistence(timeout: 5))
        app.buttons["loop.stop"].tap()
        XCTAssertTrue(waitForGone(app.buttons["loop.stop"]))
        let stopped = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'Stopped'")).firstMatch
        XCTAssertTrue(stopped.waitForExistence(timeout: 5))
    }

    @MainActor
    func testChatShowsTheConversationAndAnswersThePrompt() throws {
        let app = launch()
        app.buttons["needsyou.t2"].tap()
        let pane = app.descendants(matching: .any)["focus.pane"]
        XCTAssertTrue(pane.waitForExistence(timeout: 10))
        app.buttons["focus.chat"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["chat.prompt"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Fix the README links."].exists)
        app.buttons["chat.option.Allow"].tap()
        // The demo's program echoes what the option sends.
        app.buttons["focus.terminal"].tap()
        XCTAssertTrue(waitFor(pane, valueContaining: "(y/n) y"))
    }

    @MainActor
    func testGoToTaskPicksARowWithTheArrowKeys() throws {
        let app = launch()
        app.typeKey("p", modifierFlags: .command)
        let field = app.textFields["goto.field"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        // docs-audit needs the user, so it is first; ↓ picks fix-login.
        XCTAssertEqual(app.descendants(matching: .any)["goto.t2"].value as? String, "selected")
        app.typeKey(.downArrow, modifierFlags: [])
        XCTAssertEqual(app.descendants(matching: .any)["goto.t1"].value as? String, "selected")
        XCTAssertNotEqual(app.descendants(matching: .any)["goto.t2"].value as? String, "selected")
        field.typeText("\n")
        let pane = app.descendants(matching: .any)["focus.pane"]
        XCTAssertTrue(pane.waitForExistence(timeout: 10))
        XCTAssertTrue(waitFor(pane, valueContaining: "session now refreshes"))
    }

    @MainActor
    func testGoToTaskOpensItInFocus() throws {
        let app = launch()
        app.typeKey("p", modifierFlags: .command)
        let field = app.textFields["goto.field"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.typeText("docs\n")
        let pane = app.descendants(matching: .any)["focus.pane"]
        XCTAssertTrue(pane.waitForExistence(timeout: 10))
        XCTAssertTrue(waitFor(pane, valueContaining: "Allow edits to README.md"))
    }

    @MainActor
    func testDisconnectReturnsToTheHostsAndAHostCanBeAdded() throws {
        let app = launch()
        app.buttons["home.host"].tap()
        app.buttons["Disconnect"].tap()
        let add = app.buttons["next.addhost"]
        XCTAssertTrue(add.waitForExistence(timeout: 5))
        add.tap()
        let address = app.textFields["host-address"]
        XCTAssertTrue(address.waitForExistence(timeout: 5))
        app.textFields["host-name"].tap()
        app.textFields["host-name"].typeText("Nowhere")
        address.tap()
        address.typeText("127.0.0.1")
        app.textFields["host-user"].tap()
        app.textFields["host-user"].typeText("me")
        // Port 22 on the simulator's Mac may answer; a closed port fails at once.
        app.buttons["Connect"].tap()
        // Each saved host is a switch that says whether the app connects to it (ADR 0109).
        XCTAssertTrue(app.switches["host.connects.Nowhere"].firstMatch.waitForExistence(timeout: 5))
        let link = app.staticTexts["next.link"]
        XCTAssertTrue(XCTWaiter().wait(for: [expectation(
            for: NSPredicate(format: "NOT (label IN %@)", ["Connecting…", "Not connected"]), evaluatedWith: link)],
            timeout: 20) == .completed)
    }

    /// On a phone an item covers the Inbox until it is done: go back to the list.
    func backToList(_ app: XCUIApplication) {
        let back = app.navigationBars.buttons.firstMatch
        if back.exists, back.isHittable { back.tap() }
        XCTAssertTrue(app.descendants(matching: .any)["inbox.list"].waitForExistence(timeout: 5))
    }

    /// Projects: the phone's tab, or the tablet sidebar's segment.
    func showWork(_ app: XCUIApplication) {
        show(app, tab: "Projects", segment: "mode.work")
    }

    /// The page of a Project; else of the demo Workspace `app`, whose work has none.
    func openProject(_ app: XCUIApplication, _ project: String = "none.app") {
        let row = app.buttons["work.project.\(project)"]
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.tap()
        XCTAssertTrue(app.staticTexts["project.title"].waitForExistence(timeout: 5))
    }

    /// Back from a Thread to its Project's page.
    func backToProject(_ app: XCUIApplication) {
        let back = app.buttons["work.back"]
        if back.exists { back.tap() } else { app.navigationBars.buttons.firstMatch.tap() }
        XCTAssertTrue(app.staticTexts["project.title"].waitForExistence(timeout: 5))
    }

    func openThread(_ id: String, in app: XCUIApplication) {
        openProject(app)
        let row = app.buttons["project.thread.\(id)"]
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.tap()
        XCTAssertTrue(app.staticTexts["thread.title"].waitForExistence(timeout: 5))
    }

    /// Projects, the Thread of the demo's Task, then the Task.
    func openTask(_ id: String, in app: XCUIApplication) {
        showWork(app)
        openThread(["t1": "th1", "t2": "th2", "t10": "th3"][id] ?? "", in: app)
        let task = app.buttons["thread.task.\(id)"]
        scrollTo(task, in: app)
        task.tap()
    }

    /// New Task is in the menu of Projects' message field.
    func openNewTask(_ app: XCUIApplication) {
        showWork(app)
        let more = app.buttons["work.more"]
        XCTAssertTrue(more.waitForExistence(timeout: 10))
        more.tap()
        app.buttons["home.newtask"].tap()
    }

    /// A started Task does not open by itself (ADR 0127): the notice's Open does.
    func openStarted(_ app: XCUIApplication) {
        let open = app.buttons["started.open"]
        XCTAssertTrue(open.waitForExistence(timeout: 10))
        XCTAssertFalse(app.descendants(matching: .any)["focus.pane"].exists)
        open.tap()
    }

    /// The Routines: the phone's tab, or the tablet sidebar's segment.
    /// Routines without a Bot are a section of Bots (ADR 0086).
    func showRoutines(_ app: XCUIApplication) {
        showBots(app)
    }

    /// Bots: the phone's tab, or the tablet sidebar's segment.
    func showBots(_ app: XCUIApplication) {
        show(app, tab: "Bots", segment: "home.bots")
    }

    /// The layout follows the size class: a phone has tabs, a tablet segments.
    func show(_ app: XCUIApplication, tab: String, segment: String) {
        let button = app.tabBars.buttons[tab]
        if button.exists { button.tap() } else { app.buttons[segment].tap() }
    }

    /// A Form's switch takes taps on its knob, at the trailing edge.
    func turnOn(_ s: XCUIElement) {
        if s.value as? String != "1" { s.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).tap() }
        XCTAssertTrue(XCTWaiter().wait(for: [expectation(for: NSPredicate(format: "value == '1'"), evaluatedWith: s)],
                                       timeout: 5) == .completed)
    }

    func waitFor(_ e: XCUIElement, valueContaining text: String) -> Bool {
        let p = NSPredicate(format: "value CONTAINS %@", text)
        return XCTWaiter().wait(for: [expectation(for: p, evaluatedWith: e)], timeout: 10) == .completed
    }

    func waitFor(_ e: XCUIElement, labelContaining text: String) -> Bool {
        let p = NSPredicate(format: "label CONTAINS %@", text)
        return XCTWaiter().wait(for: [expectation(for: p, evaluatedWith: e)], timeout: 10) == .completed
    }

    func waitForGone(_ e: XCUIElement) -> Bool {
        let p = NSPredicate(format: "exists == false")
        return XCTWaiter().wait(for: [expectation(for: p, evaluatedWith: e)], timeout: 10) == .completed
    }
}
