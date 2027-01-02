import AppKit
import XCTest

/// Images in the replies of a Chat (ADR 0151), against `-demo-images`.
extension MacNextTests {
    @MainActor
    func testImagesOfAReplyShowWhereTheyAreWritten() throws {
        let app = openImagesChat()
        // One that is gone has its text and why; one on the web is only its text.
        let gone = app.descendants(matching: .any)["chat.image.error"].firstMatch
        XCTAssertTrue(gone.waitForExistence(timeout: 10))
        XCTAssertTrue(gone.label.contains("The first draft") && gone.label.contains("The image is not on the host."), gone.label)
        XCTAssertFalse(picture("A logo on the web", app).exists)
        let board = picture("Layout A and B side by side", app)
        scroll(app, to: board)
        attachScreenshot(app, "chat-reply-images")
    }

    @MainActor
    func testAnImageOfAReplyOpensLarge() throws {
        let app = openImagesChat()
        let board = picture("Layout A and B side by side", app)
        scroll(app, to: board)
        board.click()
        XCTAssertTrue(app.descendants(matching: .any)["chat.viewer.image"].firstMatch.waitForExistence(timeout: 5))
        attachScreenshot(app, "chat-image-large")
        app.buttons["chat.viewer.close"].firstMatch.click()
        XCTAssertTrue(app.descendants(matching: .any)["chat.viewer.image"].firstMatch.waitForNonExistence(timeout: 5))
    }

    /// A generated image shows; those the agent only looked at open with a click.
    @MainActor
    func testImagesTheAgentOpenedAreFolded() throws {
        let app = openImagesChat()
        let fold = app.buttons["chat.tool.images"].firstMatch
        scroll(app, to: fold)
        attachScreenshot(app, "chat-tool-images-folded")
        XCTAssertTrue(picture("Generated image", app).waitForExistence(timeout: 10))
        XCTAssertFalse(picture("phone.png", app).exists)
        fold.click()
        XCTAssertTrue(picture("phone.png", app).waitForExistence(timeout: 10))
        XCTAssertTrue(app.descendants(matching: .any)["chat.tool.images.unknown"].firstMatch.exists)
        attachScreenshot(app, "chat-tool-images")
    }

    @MainActor
    private func openImagesChat() -> XCUIApplication {
        let app = launch("-demo-images")
        openThread("th1", in: app)
        showChat(app)
        XCTAssertTrue(app.staticTexts.matching(identifier: "chat.assistant").firstMatch.waitForExistence(timeout: 10))
        return app
    }

    @MainActor
    private func picture(_ name: String, _ app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "identifier == 'chat.image' AND label == %@", name)).firstMatch
    }

    @MainActor
    private func scroll(_ app: XCUIApplication, to target: XCUIElement) {
        let list = app.descendants(matching: .any)["chat.list"].firstMatch
        for _ in 0..<20 where !(target.exists && target.isHittable) { list.scroll(byDeltaX: 0, deltaY: 200) }
        XCTAssertTrue(target.exists)
    }
}
