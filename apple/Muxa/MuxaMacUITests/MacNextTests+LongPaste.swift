import AppKit
import XCTest

/// A long text with many lines goes into a message field without stopping the app.
/// The field this replaced took minutes for these 400 lines; the limit leaves room for a slow Mac.
extension MacNextTests {
    private static let limit: TimeInterval = 15

    @MainActor
    func testALongTextPastesIntoTheMessageToTheBot() throws {
        keepClipboard()
        let app = launch()
        app.buttons["mode.work"].click()
        let field = app.textViews["work.field"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        let oneLine = field.frame.height
        paste(into: field, app)
        XCTAssertGreaterThan(field.frame.height, oneLine * 3, "the field grows with the text")
        XCTAssertLessThan(field.frame.height, oneLine * 8, "and then scrolls")
    }

    /// The long text also shows in the Thread's History once it is sent, folded.
    @MainActor
    func testALongTextPastesIntoAThreadAndFoldsInItsHistory() throws {
        keepClipboard()
        let app = launch()
        app.buttons["mode.work"].click()
        let row = app.buttons["work.thread.th1"]
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.click()
        let field = app.textViews["thread.field"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        paste(into: field, app)
        let start = Date()
        app.buttons["thread.send"].firstMatch.click()
        let said = app.staticTexts.matching(NSPredicate(format: "value BEGINSWITH '1 Line'")).firstMatch
        XCTAssertTrue(said.waitForExistence(timeout: Self.limit))
        XCTAssertLessThan(Date().timeIntervalSince(start), Self.limit)
        XCTAssertFalse((said.value as? String ?? "").contains("\n400 Line"), "the History shows the start")
        XCTAssertTrue(app.buttons["thread.log.more"].firstMatch.exists)
    }

    @MainActor
    func testALongMessageFoldsInTheBotsChatAndOpens() throws {
        keepClipboard()
        let app = launch()
        app.buttons["mode.work"].click()
        let field = app.textViews["work.field"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        paste(into: field, app)
        app.typeKey(.return, modifierFlags: [])
        let open = app.buttons["work.chat"].firstMatch
        XCTAssertTrue(open.waitForExistence(timeout: Self.limit))
        open.click()
        let said = app.staticTexts.matching(NSPredicate(format: "identifier == 'chat.user' AND value BEGINSWITH '1 Line'")).firstMatch
        XCTAssertTrue(said.waitForExistence(timeout: Self.limit))
        XCTAssertFalse((said.value as? String ?? "").contains("\n21 Line"), "a long message shows its start")
        app.buttons["chat.user.more"].firstMatch.click()
        let whole = NSPredicate(format: "value CONTAINS '400 Line'")
        XCTAssertEqual(XCTWaiter().wait(for: [expectation(for: whole, evaluatedWith: said)], timeout: Self.limit), .completed)
    }

    @MainActor
    func testReturnShiftReturnAndTypedQuotesInAMessage() throws {
        let app = launch()
        app.buttons["mode.work"].click()
        let field = app.textViews["work.field"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.click()
        app.typeText("say \"hi\" --now ")
        app.typeKey(.return, modifierFlags: .shift)
        app.typeText("b")
        XCTAssertEqual(field.value as? String, "say \"hi\" --now \nb")
        app.typeKey(.return, modifierFlags: [])
        let empty = NSPredicate(format: "value == ''")
        XCTAssertEqual(XCTWaiter().wait(for: [expectation(for: empty, evaluatedWith: field)], timeout: 5), .completed, "Return sends")
    }

    @MainActor
    private func paste(into field: XCUIElement, _ app: XCUIApplication) {
        let text = (1...400).map { "\($0) Line of a long text that someone pastes" }.joined(separator: "\n")
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        field.click()
        let start = Date()
        app.typeKey("v", modifierFlags: .command)
        app.typeText("x")
        XCTAssertEqual(field.value as? String, text + "x", "nothing of the text is lost")
        XCTAssertLessThan(Date().timeIntervalSince(start), Self.limit)
    }
}
