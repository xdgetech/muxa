import AppKit
import XCTest

/// The text of a Chat selects where it is, and copies as it reads (ADR 0150).
extension MacNextTests {
    private static let reply = """
        The session now refreshes 60 s early in session.ts.

        更新に失敗したときは、一度だけやり直します。

        - Keeps the old token until the new one works
        - Signs out only when the server says so
          - 理由は画面に出ます

        function refresh(token: Token) {
            // 期限の前に更新する
            return renew(token);
        }

        Suite\tRun\tFailed
        Login\t12\t0
        更新\t30\t1

        Shall I open a pull request?
        """
    private static let code = """
        function refresh(token: Token) {
            // 期限の前に更新する
            return renew(token);
        }
        """

    @MainActor
    func testADragSelectsThroughAReplysListCodeAndTable() throws {
        keepClipboard()
        let app = launch("-demo-text")
        openTextChat(app)
        let reply = shownMessage("chat.assistant", app)
        drag(over: reply)
        attachScreenshot(app, "selected")
        XCTAssertEqual(copied(app), Self.reply)

        point(reply, x: 60, y: 8).rightClick()
        let copy = app.menuItems["Copy"].firstMatch
        XCTAssertTrue(copy.waitForExistence(timeout: 5), "a right click on the selection offers Copy")
        attachScreenshot(app, "menu")
        NSPasteboard.general.clearContents()
        copy.click()
        XCTAssertEqual(NSPasteboard.general.string(forType: .string), Self.reply)
    }

    @MainActor
    func testTheUsersMessageAndAToolsResultSelect() throws {
        keepClipboard()
        let app = launch("-demo-text")
        openTextChat(app)
        drag(over: shownMessage("chat.user", app))
        XCTAssertEqual(copied(app), "Refresh the session before it expires.\n期限の 60 秒前に更新してください。")
        let result = shownMessage("chat.tool.result", app)
        drag(over: result, toY: 20)
        XCTAssertEqual(copied(app), "test session::case_1 ... ok\ntest session::case_2 ... ok")
        XCTAssertEqual(result.value as? String, (1...12).map { "test session::case_\($0) ... ok" }.joined(separator: "\n"))
    }

    @MainActor
    func testCopyButtonsShowUnderThePointer() throws {
        keepClipboard()
        let app = launch("-demo-text")
        openTextChat(app)
        shownMessage("chat.tool.result", app).hover()
        let button = app.buttons.matching(identifier: "chat.copy").firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 5))
        NSPasteboard.general.clearContents()
        button.click()
        let whole = NSPasteboard.general.string(forType: .string) ?? ""
        XCTAssertTrue(whole.hasPrefix("Bash cargo test session\n") && whole.hasSuffix("case_12 ... ok"), "all of the result: \(whole)")

        shownMessage("chat.assistant", app).hover()
        let code = app.buttons["chat.copy.code"].firstMatch
        XCTAssertTrue(code.waitForExistence(timeout: 5))
        attachScreenshot(app, "buttons")
        code.click()
        XCTAssertEqual(NSPasteboard.general.string(forType: .string), Self.code)
    }

    /// ⌘C belongs to where the selection is: the message, then the field.
    @MainActor
    func testCopyTakesTheFieldsTextOnceTheFieldHasTheKeyboard() throws {
        keepClipboard()
        let app = launch("-demo-text")
        openTextChat(app)
        point(shownMessage("chat.user", app), x: 10, y: 8).doubleClick()
        XCTAssertEqual(copied(app), "Refresh")
        let field = app.textViews["chat.field"].firstMatch
        field.click()
        app.typeText("typed")
        app.typeKey("a", modifierFlags: .command)
        XCTAssertEqual(copied(app), "typed")
    }

    /// Chat beside a Thread and a Bot's talk have their own tests.
    @MainActor
    func testTheTextSelectsInTheProjectsChat() throws {
        keepClipboard()
        let app = launch("-demo-text")
        app.buttons["mode.work"].click()
        let field = app.textViews["work.field"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.click()
        app.typeText("The login fails after an hour\r")
        let open = app.buttons["work.chat"].firstMatch
        XCTAssertTrue(open.waitForExistence(timeout: 10))
        open.click()
        drag(over: shownMessage("chat.user", app))
        XCTAssertEqual(copied(app), "The login fails after an hour")
    }

    @MainActor
    func testTheTextSelectsInFocus() throws {
        keepClipboard()
        let app = launch("-demo-text")
        makeRoom(app)
        openThread("th1", in: app)
        app.buttons["thread.opentask"].click()
        XCTAssertTrue(app.descendants(matching: .any)["focus.pane"].waitForExistence(timeout: 10))
        if !app.textViews["chat.field"].waitForExistence(timeout: 2) { app.typeKey("c", modifierFlags: [.command, .shift]) }
        drag(over: shownMessage("chat.user", app))
        attachScreenshot(app, "focus-selected")
        XCTAssertEqual(copied(app), "Refresh the session before it expires.\n期限の 60 秒前に更新してください。")
    }

    // MARK: Parts

    @MainActor
    private func openTextChat(_ app: XCUIApplication) {
        makeRoom(app)
        openThread("th1", in: app)
        showChat(app)
    }

    /// The whole demo Chat is on screen.
    @MainActor
    private func makeRoom(_ app: XCUIApplication) {
        let first = app.windows.firstMatch.frame.size
        addTeardownBlock { @MainActor [self] in resize(app.windows.firstMatch, to: first) }
        resize(app.windows.firstMatch, to: CGSize(width: 1300, height: 860))
    }

    @MainActor
    private func shownMessage(_ id: String, _ app: XCUIApplication) -> XCUIElement {
        let text = app.staticTexts.matching(identifier: id).firstMatch
        XCTAssertTrue(text.waitForExistence(timeout: 10), id)
        return text
    }

    @MainActor
    private func point(_ e: XCUIElement, x: CGFloat, y: CGFloat) -> XCUICoordinate {
        e.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: x, dy: y))
    }

    /// From before the first character to after the last, or to the end of the line at `toY`.
    @MainActor
    private func drag(over e: XCUIElement, toY: CGFloat? = nil) {
        let size = e.frame.size
        point(e, x: 1, y: 6).click(forDuration: 0.1, thenDragTo: point(e, x: size.width - 2, y: toY ?? size.height - 5),
                                   withVelocity: 800, thenHoldForDuration: 0.1)
    }

    @MainActor
    private func copied(_ app: XCUIApplication) -> String? {
        NSPasteboard.general.clearContents()
        app.typeKey("c", modifierFlags: .command)
        for _ in 0..<20 where NSPasteboard.general.string(forType: .string) == nil { usleep(100_000) }
        return NSPasteboard.general.string(forType: .string)
    }
}
