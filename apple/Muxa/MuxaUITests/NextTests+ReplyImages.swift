import XCTest

/// Images in the replies of a Chat (ADR 0151), against `-demo-images`.
extension NextTests {
    @MainActor
    func testImagesOfAReplyShowAndOpenLarge() throws {
        let app = openImagesChat()
        let gone = app.descendants(matching: .any)["chat.image.error"].firstMatch
        XCTAssertTrue(gone.waitForExistence(timeout: 10))
        XCTAssertTrue(gone.label.contains("The first draft") && gone.label.contains("The image is not on the host."), gone.label)
        let board = picture("Layout A and B side by side", app)
        for _ in 0..<6 where !(board.exists && board.isHittable) { imagesChatList(app).swipeDown(velocity: .slow) }
        keepScreenshot("chat-reply-images")
        board.tap()
        XCTAssertTrue(app.descendants(matching: .any)["chat.viewer.image"].firstMatch.waitForExistence(timeout: 5))
        keepScreenshot("chat-image-large")
        app.buttons["chat.viewer.close"].tap()
        let fold = app.buttons["chat.tool.images"].firstMatch
        for _ in 0..<6 where !(fold.exists && fold.isHittable) { imagesChatList(app).swipeDown(velocity: .slow) }
        fold.tap()
        XCTAssertTrue(picture("phone.png", app).waitForExistence(timeout: 10))
    }

    @MainActor
    func openImagesChat() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-demo-images"]
        app.launch()
        XCTAssertTrue(app.descendants(matching: .any)["item.d1"].waitForExistence(timeout: 10))
        showWork(app)
        openThread("th1", in: app)
        app.buttons["thread.chat"].tap()
        XCTAssertTrue(chatMessage("Which layout do you want?", app).waitForExistence(timeout: 10))
        return app
    }

    @MainActor
    func imagesChatList(_ app: XCUIApplication) -> XCUIElement { app.descendants(matching: .any)["chat.list"].firstMatch }

    @MainActor
    func chatMessage(_ text: String, _ app: XCUIApplication) -> XCUIElement {
        app.textViews.matching(NSPredicate(format: "identifier == 'chat.assistant' AND value CONTAINS %@", text)).firstMatch
    }

    @MainActor
    private func picture(_ name: String, _ app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "identifier == 'chat.image' AND label == %@", name)).firstMatch
    }

    @MainActor
    func keepScreenshot(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }
}
