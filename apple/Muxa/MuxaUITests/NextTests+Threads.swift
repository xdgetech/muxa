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
        app.buttons["thread.done"].tap()
        let force = app.alerts.buttons["thread.done.force"].firstMatch
        XCTAssertTrue(force.waitForExistence(timeout: 10))
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "thread-done-asks"
        shot.lifetime = .keepAlways
        add(shot)
        app.alerts.buttons["Cancel"].firstMatch.tap()
        let state = app.staticTexts["thread.state"]
        XCTAssertTrue(waitFor(state, labelContaining: "Open"))
        app.buttons["thread.done"].tap()
        XCTAssertTrue(force.waitForExistence(timeout: 10))
        force.tap()
        let done = NSPredicate(format: "label CONTAINS 'Done'")
        XCTAssertEqual(XCTWaiter().wait(for: [expectation(for: done, evaluatedWith: state)], timeout: 10), .completed)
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
