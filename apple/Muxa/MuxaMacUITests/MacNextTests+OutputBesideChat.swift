import XCTest

/// An open output takes the place of the Thread's page, and Chat stays beside it (ADR 0148).
extension MacNextTests {
    @MainActor
    func testTheUserChatsBesideAnOpenOutput() throws {
        let app = launch()
        openThread("th1", in: app)
        showChat(app)
        app.buttons["thread.output.screenshots/login.png"].click()
        XCTAssertTrue(app.descendants(matching: .any)["output.image"].firstMatch.waitForExistence(timeout: 10))
        XCTAssertFalse(app.sheets.firstMatch.exists)
        attachScreenshot(app, "output-beside-chat")
        let chat = app.descendants(matching: .any)["chat.field"].firstMatch
        XCTAssertTrue(chat.isHittable)
        chat.click()
        chat.typeText("Make the button larger")
        // The arrows and Esc belong to the text.
        app.typeKey(.leftArrow, modifierFlags: [])
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertEqual(app.staticTexts["output.title"].value as? String, "login.png")
        app.typeKey(.return, modifierFlags: [])
        let said = app.staticTexts.matching(identifier: "chat.user").containing(NSPredicate(format: "value CONTAINS 'button larger'"))
        XCTAssertTrue(said.firstMatch.waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["output.title"].exists, "a message leaves the output open")

        // The output over Chat, and Chat again.
        let fill = app.buttons["output.fill"]
        fill.click()
        XCTAssertTrue(waitForGone(chat))
        attachScreenshot(app, "output-over-chat")
        fill.click()
        XCTAssertTrue(chat.waitForExistence(timeout: 5))
        app.descendants(matching: .any)["output.image"].firstMatch.click()
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(waitForGone(app.staticTexts["output.title"]))
        XCTAssertTrue(app.staticTexts["thread.title"].isHittable)
        XCTAssertTrue(chat.exists)
    }

    /// Chat was closed: the open output has a button for it.
    @MainActor
    func testAnOpenOutputShowsAClosedChat() throws {
        let app = launch()
        openThread("th1", in: app)
        showChat(app)
        let close = app.buttons["thread.chat.close"]
        close.click()
        app.buttons["thread.output.PLAN.md"].click()
        XCTAssertTrue(app.buttons["output.fill"].waitForExistence(timeout: 5))
        XCTAssertFalse(close.exists)
        app.buttons["output.fill"].click()
        XCTAssertTrue(close.waitForExistence(timeout: 5))
        attachScreenshot(app, "output-markdown-beside-chat")
    }

    /// All Files and the changes are beside Chat too, where Return sends and does not close them.
    @MainActor
    func testTheReaderIsBesideChat() throws {
        let app = launch()
        openThread("th1", in: app)
        showChat(app)
        app.buttons["thread.files.all"].click()
        XCTAssertTrue(app.descendants(matching: .any)["reader.file.PLAN.md"].waitForExistence(timeout: 10))
        let chat = app.descendants(matching: .any)["chat.field"].firstMatch
        chat.click()
        chat.typeText("Which file is new?\r")
        XCTAssertTrue(app.staticTexts.matching(identifier: "chat.user").containing(NSPredicate(format: "value CONTAINS 'file is new'")).firstMatch.waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["detail.reader.done"].exists)
        attachScreenshot(app, "reader-beside-chat")
        app.buttons["detail.reader.done"].click()
        XCTAssertTrue(waitForGone(app.buttons["detail.reader.done"]))
        XCTAssertTrue(app.staticTexts["thread.title"].isHittable)
    }
}
