import AppKit
import XCTest

/// Unsent text and files stay with whom they are for (ADR 0146), against the demo.
extension MacNextTests {
    @MainActor
    func testAProjectKeepsItsUnsentMessage() throws {
        keepClipboard()
        let app = launch()
        showWork(app)
        let one = app.buttons["work.project.none.app"], other = app.buttons["work.project.Launch"]
        one.click()
        let field = element("project.field", app)
        enter("Half a sentence", into: field)
        copyPicture()
        app.typeKey("v", modifierFlags: .command)
        XCTAssertTrue(element("image.0", app).waitForExistence(timeout: 5))
        keepShot(app, "draft-1-project-a")

        other.click()
        XCTAssertTrue(waitForPage("Launch", app))
        XCTAssertTrue(waitForNoText(field), "the other Project's field is empty")
        XCTAssertFalse(element("image.0", app).exists)
        keepShot(app, "draft-2-project-b")
        enter("For Launch", into: field)

        one.click()
        XCTAssertTrue(waitFor(field, valueContaining: "Half a sentence"))
        XCTAssertTrue(element("image.0", app).waitForExistence(timeout: 5))
        keepShot(app, "draft-3-back-in-a")
        enter(", now whole", into: field)

        // A Send clears this field, and no other one.
        app.buttons["project.send"].click()
        XCTAssertTrue(waitForNoText(field))
        XCTAssertTrue(waitForGone(element("image.0", app)))
        keepShot(app, "draft-4-sent")
        other.click()
        XCTAssertTrue(waitFor(field, valueContaining: "For Launch"))
        one.click()
        XCTAssertTrue(waitForPage("app", app))
        XCTAssertTrue(waitForNoText(field), "what was sent does not come back")
    }

    /// The field under Threads and the Bot's Chat each keep their own text.
    @MainActor
    func testThreadsAndChatKeepTheirText() throws {
        let app = launch()
        showWork(app)
        app.buttons["work.project.Launch"].click()
        enter("Under Threads", into: element("project.field", app))
        element("project.chat", app).click()
        let chat = botField(app)
        XCTAssertTrue(waitForNoText(chat))
        enter("In Chat", into: chat)
        element("project.threads", app).click()
        XCTAssertTrue(waitFor(element("project.field", app), valueContaining: "Under Threads"))
        element("project.chat", app).click()
        XCTAssertTrue(waitFor(botField(app), valueContaining: "In Chat"))
        app.buttons["work.project.none.app"].click()
        XCTAssertTrue(waitForPage("app", app))
        element("project.chat", app).click()
        XCTAssertTrue(waitForNoText(botField(app)), "another Project's Chat is empty")
    }

    @MainActor
    func testAThreadAndItsChatKeepTheirText() throws {
        let app = launch()
        showWork(app)
        let one = app.buttons["work.thread.th1"], other = app.buttons["work.thread.th3"]
        one.click()
        let field = element("thread.field", app)
        enter("About the first", into: field)
        app.buttons["thread.chat"].click()
        let chat = element("chat.field", app)
        enter("To its agent", into: chat)

        // A sheet in a narrow window.
        app.buttons["thread.chat.close"].click()
        XCTAssertTrue(waitForGone(chat))
        other.click()
        XCTAssertTrue(app.staticTexts["thread.title"].waitForExistence(timeout: 5))
        XCTAssertTrue(waitForNoText(field), "the other Thread's field is empty")
        app.buttons["work.project.none.app"].click()
        XCTAssertTrue(waitForNoText(element("project.field", app)))

        one.click()
        XCTAssertTrue(waitFor(field, valueContaining: "About the first"))
        app.buttons["thread.chat"].click()
        XCTAssertTrue(waitFor(chat, valueContaining: "To its agent"))
    }

    /// The host refuses a message while the agent waits on a choice: the text comes back, also after a look elsewhere.
    @MainActor
    func testAMessageThatDidNotGoComesBack() throws {
        let app = launch()
        showWork(app)
        app.buttons["work.thread.th2"].click()
        app.buttons["thread.chat"].click()
        let chat = element("chat.field", app)
        enter("Look at this", into: chat)
        app.buttons["chat.send"].click()
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "value CONTAINS 'waits on a choice'")).firstMatch.waitForExistence(timeout: 10))
        XCTAssertTrue(waitFor(chat, valueContaining: "Look at this"))
        app.buttons["thread.chat.close"].click()
        XCTAssertTrue(waitForGone(chat))
        app.buttons["work.thread.th1"].click()
        app.buttons["thread.chat"].click()
        XCTAssertTrue(waitForNoText(chat), "another Task's Chat is empty")
        app.buttons["thread.chat.close"].click()
        app.buttons["work.thread.th2"].click()
        app.buttons["thread.chat"].click()
        XCTAssertTrue(waitFor(chat, valueContaining: "Look at this"))
    }

    /// The list's field and a Bot's field, over a look at another part of the app.
    @MainActor
    func testTheOtherFieldsKeepTheirText() throws {
        let app = launch()
        showWork(app)
        enter("Somewhere", into: element("work.field", app))
        app.typeKey("b", modifierFlags: .command)
        XCTAssertTrue(waitForGone(element("work.field", app)))
        let talk = element("bot.home.talk", app)
        element("bot.app.pr-watch", app).click()
        element("bot.tab.home", app).click()
        enter("To this Bot", into: talk)
        showWork(app)
        XCTAssertTrue(waitForGone(talk))
        XCTAssertTrue(waitFor(element("work.field", app), valueContaining: "Somewhere"))
        app.typeKey("b", modifierFlags: .command)
        if !talk.waitForExistence(timeout: 2) { element("bot.tab.home", app).click() }
        XCTAssertTrue(waitFor(talk, valueContaining: "To this Bot"))
    }

    /// Each Task's Chat in Focus keeps its text.
    @MainActor
    func testFocusChatKeepsItsTextOverAnotherPage() throws {
        let app = launch()
        showWork(app)
        app.buttons["work.thread.th1"].click()
        app.buttons["thread.opentask"].click()
        XCTAssertTrue(element("focus.pane", app).waitForExistence(timeout: 10))
        let field = element("chat.field", app)
        if !field.waitForExistence(timeout: 2) { app.typeKey("c", modifierFlags: [.command, .shift]) }
        enter("For this Task", into: field)
        showWork(app)
        XCTAssertTrue(waitForGone(field))
        app.buttons["work.thread.th1"].click()
        app.buttons["thread.opentask"].click()
        if !field.waitForExistence(timeout: 2) { app.typeKey("c", modifierFlags: [.command, .shift]) }
        XCTAssertTrue(waitFor(field, valueContaining: "For this Task"))
    }

    // MARK: Parts

    @MainActor
    private func element(_ id: String, _ app: XCUIApplication) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }

    /// The Bot's Chat has one field before its first message and another one after.
    @MainActor
    private func botField(_ app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "identifier IN {'workspacebot.field', 'chat.field'}")).firstMatch
    }

    @MainActor
    private func enter(_ text: String, into field: XCUIElement) {
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.click()
        field.typeText(text)
    }

    @MainActor
    private func showWork(_ app: XCUIApplication) {
        app.typeKey("t", modifierFlags: [.command, .shift])
        let fold = app.buttons["work.fold.none.app"]
        XCTAssertTrue(fold.waitForExistence(timeout: 5))
        if fold.value as? String == "closed" { fold.click() }
        XCTAssertTrue(app.buttons["work.thread.th1"].waitForExistence(timeout: 5))
    }

    @MainActor
    private func waitForPage(_ title: String, _ app: XCUIApplication) -> Bool {
        waitFor(app.staticTexts["project.title"], labelContaining: title)
    }

    private func waitForNoText(_ field: XCUIElement) -> Bool {
        let p = NSPredicate(format: "exists == true AND (value == '' OR value == nil)")
        return XCTWaiter().wait(for: [expectation(for: p, evaluatedWith: field)], timeout: 8) == .completed
    }

    private func copyPicture() {
        let image = NSImage(size: NSSize(width: 120, height: 80), flipped: false) { NSColor.systemTeal.setFill(); $0.fill(); return true }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setData(image.tiffRepresentation, forType: .tiff)
    }

    @MainActor
    private func keepShot(_ app: XCUIApplication, _ name: String) {
        let shot = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }
}
