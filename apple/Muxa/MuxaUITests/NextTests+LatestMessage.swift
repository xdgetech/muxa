import XCTest

/// The way back to the end of a Chat (ADR 0152), against `-demo-images`.
extension NextTests {
    @MainActor
    func testTheButtonGoesToTheLatestMessageAndFollows() throws {
        let app = openImagesChat()
        XCTAssertFalse(latest(app).exists)
        for _ in 0..<4 { imagesChatList(app).swipeDown(velocity: .fast) }
        XCTAssertTrue(latest(app).waitForExistence(timeout: 5))
        XCTAssertLessThanOrEqual(latest(app).frame.maxY, app.textViews["chat.field"].firstMatch.frame.minY)
        XCTAssertLessThanOrEqual(imagesChatList(app).frame.maxY, latest(app).frame.minY + 1, "it covers no text")
        keepScreenshot("chat-latest")
        latest(app).tap()
        XCTAssertTrue(latest(app).waitForNonExistence(timeout: 5))
        XCTAssertTrue(chatMessage("Which layout do you want?", app).isHittable)
        let field = app.textViews["chat.field"].firstMatch
        field.tap()
        field.typeText("Go on")
        app.buttons["chat.send"].firstMatch.tap()
        XCTAssertTrue(chatMessage("Step 6 of 30", app).waitForExistence(timeout: 15))
        XCTAssertFalse(latest(app).exists)
        for _ in 0..<2 { imagesChatList(app).swipeDown(velocity: .fast) }
        let news = app.buttons.matching(NSPredicate(format: "identifier == 'chat.latest' AND label == 'Go to the new messages'")).firstMatch
        XCTAssertTrue(news.waitForExistence(timeout: 5))
        news.tap()
        let last = chatMessage("Step 16 of 30", app)
        XCTAssertTrue(last.waitForExistence(timeout: 20))
        XCTAssertLessThanOrEqual(last.frame.maxY, imagesChatList(app).frame.maxY + 1)
        XCTAssertFalse(latest(app).exists)
    }

    @MainActor
    private func latest(_ app: XCUIApplication) -> XCUIElement { app.buttons["chat.latest"].firstMatch }
}
