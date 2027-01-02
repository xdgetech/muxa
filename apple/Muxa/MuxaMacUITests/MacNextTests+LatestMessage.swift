import XCTest

/// The way back to the end of a long Chat with images, whose agent answers line by line (`-demo-images`).
extension MacNextTests {
    @MainActor
    func testTheButtonGoesToTheEndOfALongChat() throws {
        let app = openLongChat()
        XCTAssertFalse(latest(app).exists, "nothing to go to at the end")
        scrollUp(app, by: 6000)
        XCTAssertTrue(latest(app).waitForExistence(timeout: 5))
        XCTAssertEqual(latest(app).label, "Go to the latest message")
        let field = app.descendants(matching: .any)["chat.field"].firstMatch.frame
        XCTAssertLessThanOrEqual(latest(app).frame.maxY, field.minY)
        XCTAssertLessThanOrEqual(list(app).frame.maxY, latest(app).frame.minY + 1, "it covers no text")
        attachScreenshot(app, "chat-latest")
        latest(app).click()
        XCTAssertTrue(latest(app).waitForNonExistence(timeout: 5))
        assertEnd("Which layout do you want?", app)
        scrollUp(app, by: 1500)
        XCTAssertTrue(latest(app).waitForExistence(timeout: 5))
        scrollUp(app, by: -9000)
        XCTAssertTrue(latest(app).waitForNonExistence(timeout: 5), "the user came back by hand")
    }

    /// A reply that grows is followed at the end, and never moves what the user reads further up.
    @MainActor
    func testAReplyThatGrowsIsFollowedOnlyFromTheEnd() throws {
        let app = openLongChat()
        write("Go on", app)
        assertEnd("Step 7 of 30 is done.", app, timeout: 10)
        XCTAssertFalse(latest(app).exists)
        scrollUp(app, by: 2500)
        XCTAssertTrue(latest(app).waitForExistence(timeout: 5))
        let area = list(app).frame
        // A row outside the list has an empty frame, or a wrong one.
        let users = app.staticTexts.matching(identifier: "chat.user")
        let text = try XCTUnwrap(users.allElementsBoundByIndex.first { !$0.frame.isEmpty && area.contains($0.frame) }?.value as? String)
        let seen = users.matching(NSPredicate(format: "value == %@", text)).firstMatch
        let place = seen.frame.minY
        let news = app.buttons.matching(NSPredicate(format: "identifier == 'chat.latest' AND label == 'Go to the new messages'")).firstMatch
        XCTAssertTrue(news.waitForExistence(timeout: 5))
        attachScreenshot(app, "chat-latest-new")
        XCTAssertEqual(seen.frame.minY, place, accuracy: 1, "what the user reads stays")
        app.typeKey(.downArrow, modifierFlags: [.command, .control])
        XCTAssertTrue(latest(app).waitForNonExistence(timeout: 5))
        assertEnd("Step 16 of 30 is done.", app, timeout: 20)
        XCTAssertFalse(latest(app).exists)
    }

    @MainActor
    private func openLongChat() -> XCUIApplication {
        let app = launch("-demo-images")
        openThread("th1", in: app)
        showChat(app)
        assertEnd("Which layout do you want?", app)
        return app
    }

    @MainActor
    private func latest(_ app: XCUIApplication) -> XCUIElement { app.buttons["chat.latest"].firstMatch }

    @MainActor
    private func list(_ app: XCUIApplication) -> XCUIElement { app.descendants(matching: .any)["chat.list"].firstMatch }

    @MainActor
    private func scrollUp(_ app: XCUIApplication, by points: CGFloat) { list(app).scroll(byDeltaX: 0, deltaY: points) }

    @MainActor
    private func write(_ text: String, _ app: XCUIApplication) {
        let field = app.descendants(matching: .any)["chat.field"].firstMatch
        field.click()
        field.typeText(text)
        app.buttons["chat.send"].firstMatch.click()
    }

    /// The last message, which contains `text`, ends inside the list.
    @MainActor
    private func assertEnd(_ text: String, _ app: XCUIApplication, timeout: TimeInterval = 10, line: UInt = #line) {
        let last = app.staticTexts.matching(NSPredicate(format: "identifier == 'chat.assistant' AND (value CONTAINS %@ OR label CONTAINS %@)", text, text)).firstMatch
        XCTAssertTrue(last.waitForExistence(timeout: timeout), text, line: line)
        usleep(300_000)
        XCTAssertLessThanOrEqual(last.frame.maxY, list(app).frame.maxY + 1, line: line)
        XCTAssertGreaterThan(last.frame.maxY, list(app).frame.maxY - 90, line: line)
    }
}
