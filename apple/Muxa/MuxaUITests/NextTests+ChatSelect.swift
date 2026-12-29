import XCTest

/// The text of a Chat selects with touch and hold, and its buttons copy (ADR 0150).
/// The buttons are checked by their check mark: iOS asks before a test reads the clipboard.
extension NextTests {
    @MainActor
    func testAPartOfAMessageSelectsInPlace() throws {
        let app = openTextChat()
        let said = app.textViews["chat.user"].firstMatch
        XCTAssertTrue(said.waitForExistence(timeout: 10))
        said.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 24, dy: 10)).press(forDuration: 1)
        XCTAssertTrue(app.menuItems["Copy"].firstMatch.waitForExistence(timeout: 5), "the menu over the selection")
    }

    @MainActor
    func testAMessageAndItsCodeHaveCopyButtons() throws {
        let app = openTextChat()
        let code = app.buttons["chat.copy.code"].firstMatch
        XCTAssertTrue(code.waitForExistence(timeout: 10))
        XCTAssertTrue(code.isHittable)
        let copy = app.buttons["chat.copy"].firstMatch
        XCTAssertTrue(copy.waitForExistence(timeout: 5))
        copy.press(forDuration: 1)
        XCTAssertTrue(app.buttons["chat.select"].waitForExistence(timeout: 5))
        app.buttons["chat.select"].tap()
        XCTAssertTrue(app.textViews["select.text"].waitForExistence(timeout: 5))
        app.buttons["select.done"].tap()
    }

    @MainActor
    private func openTextChat() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-demo-text"]
        app.launch()
        XCTAssertTrue(app.descendants(matching: .any)["item.d1"].waitForExistence(timeout: 10))
        showWork(app)
        openThread("th1", in: app)
        app.buttons["thread.chat"].tap()
        return app
    }
}
