import AppKit
import XCTest

/// pr-watch's talk on its Bot page: its text copies, and Close asks about the chat.
extension MacNextTests {
    @MainActor
    private func openTalk(_ app: XCUIApplication) {
        openPrWatchsHome(app)
        let talk = app.descendants(matching: .any)["bot.terminal.t7"]
        XCTAssertTrue(talk.waitForExistence(timeout: 5))
        talk.click()
        XCTAssertTrue(app.descendants(matching: .any)["chat.assistant"].firstMatch.waitForExistence(timeout: 5))
    }

    @MainActor
    func testUploadAFileFromBotChat() throws {
        let app = launch()
        app.typeKey("b", modifierFlags: .command)
        let bot = app.descendants(matching: .any)["bot.app.pr-watch"]
        XCTAssertTrue(bot.waitForExistence(timeout: 5))
        bot.click()
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".txt")
        try Data("Bot chat upload".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }

        let upload = app.buttons["focus.upload"]
        XCTAssertTrue(upload.waitForExistence(timeout: 5))
        upload.click()
        let sheet = app.sheets.firstMatch
        XCTAssertTrue(sheet.waitForExistence(timeout: 5))
        app.typeKey("g", modifierFlags: [.command, .shift])
        app.typeText(file.path + "\r")
        sheet.buttons["Open"].click()
        XCTAssertTrue(waitFor(upload, valueContaining: "uploaded"))
    }

    /// A Bot's chat, opened or come back to from Terminal, takes typing with no click.
    @MainActor
    func testABotChatOpensWithItsMessageFieldFocused() throws {
        let app = launch()
        app.typeKey("b", modifierFlags: .command)
        let bot = app.descendants(matching: .any)["bot.app.pr-watch"]
        XCTAssertTrue(bot.waitForExistence(timeout: 5))
        bot.click()
        let field = app.textViews["chat.field"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        XCTAssertTrue(waitForFocus(field))
        app.typeText("Hello")
        XCTAssertEqual(field.value as? String, "Hello")

        app.buttons["bot.view.terminal"].click()
        XCTAssertTrue(waitForGone(field))
        app.buttons["bot.view.chat"].click()
        XCTAssertTrue(waitForFocus(field))
        app.typeText(" again")
        XCTAssertEqual(field.value as? String, "Hello again")
    }

    private func waitForFocus(_ e: XCUIElement) -> Bool {
        let p = NSPredicate(format: "hasKeyboardFocus == true")
        return XCTWaiter().wait(for: [expectation(for: p, evaluatedWith: e)], timeout: 5) == .completed
    }

    @MainActor
    func testAChatMessageIsSelectedAndCopied() throws {
        let app = launch()
        openTalk(app)
        NSPasteboard.general.clearContents()
        let user = app.staticTexts["chat.user"].firstMatch
        XCTAssertTrue(user.waitForExistence(timeout: 5))
        user.doubleClick()
        app.typeKey("c", modifierFlags: .command)
        let word = NSPasteboard.general.string(forType: .string) ?? ""
        XCTAssertFalse(word.isEmpty, "a double click selects a word of the message")
        XCTAssertTrue("Every night, list the PRs nobody touched for a week.".contains(word))
    }

    @MainActor
    func testAChatMessageAndTheWholeChatAreCopiedFromTheMenu() throws {
        let app = launch()
        openTalk(app)
        NSPasteboard.general.clearContents()
        app.descendants(matching: .any)["chat.assistant"].firstMatch.rightClick()
        let message = app.menuItems["Copy Message"]
        XCTAssertTrue(message.waitForExistence(timeout: 5))
        message.click()
        XCTAssertEqual(NSPasteboard.general.string(forType: .string),
                       "I proposed a Routine **stale-prs** that runs at 21:00. Apply it to turn it on.")
        app.staticTexts["chat.user"].firstMatch.rightClick()
        let chat = app.menuItems["Copy Chat"]
        XCTAssertTrue(chat.waitForExistence(timeout: 5))
        chat.click()
        XCTAssertEqual(NSPasteboard.general.string(forType: .string), """
            You: Every night, list the PRs nobody touched for a week.

            I proposed a Routine **stale-prs** that runs at 21:00. Apply it to turn it on.
            """)
    }

    @MainActor
    func testClosingAChatNamesTheBotAndItsProposal() throws {
        let app = launch()
        openTalk(app)
        app.buttons["bot.chat.close"].click()
        let confirm = app.buttons["closetask.confirm"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        XCTAssertEqual(confirm.label, "Close Chat")
        let alert = app.sheets.firstMatch.exists ? app.sheets.firstMatch : app.dialogs.firstMatch
        XCTAssertTrue(alert.staticTexts["Close this chat with pr-watch?"].exists)
        let says = alert.staticTexts.matching(NSPredicate(format: "value CONTAINS 'Inbox item is marked Done' OR label CONTAINS 'Inbox item is marked Done'"))
        XCTAssertTrue(says.firstMatch.exists, "the proposal waiting in the Inbox is named")
        confirm.click()
        XCTAssertTrue(waitForGone(app.buttons["bot.chat.t7"]))
    }
}
