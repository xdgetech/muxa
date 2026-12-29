import XCTest

/// The Chat column beside a Thread: the user drags its edge, and the share of the width stays (ADR 0147).
extension MacNextTests {
    @MainActor
    func testTheChatColumnStartsAtHalfAndKeepsItsWidth() throws {
        var app = launch()
        size(app, CGSize(width: 1440, height: 850))
        openChat("th1", in: app)
        keepsShare(app)
        edge(app).doubleClick()
        XCTAssertTrue(waitForShare(0.5, app), "a double-click gives each side half")
        attachScreenshot(app, "chat-half")

        drag(app, by: -150)
        let wide = share(app)
        XCTAssertGreaterThan(wide, 0.6)
        attachScreenshot(app, "chat-wide")
        app.buttons["thread.chat.close"].click()
        openChat("th2", in: app)
        XCTAssertTrue(waitForShare(wide, app), "another Thread has the same width")

        app.terminate()
        app = launch()
        openChat("th1", in: app)
        XCTAssertTrue(waitForShare(wide, app), "and so has the next start")

        // Past both limits: each side keeps the width it can be read at.
        drag(app, by: 900)
        XCTAssertEqual(chatWidth(app), 360, accuracy: 3)
        attachScreenshot(app, "chat-narrow")
        assertWhole(app)
        drag(app, by: -900)
        XCTAssertEqual(edge(app).frame.midX - pageLeft(app), 400, accuracy: 3)
        attachScreenshot(app, "chat-widest")
        assertWhole(app)
        edge(app).doubleClick()
        XCTAssertTrue(waitForShare(0.5, app))

        let small = chatWidth(app)
        app.typeKey("f", modifierFlags: .function)
        XCTAssertTrue(poll { chatWidth(app) > small + 50 }, "full screen gives both sides more")
        XCTAssertTrue(waitForShare(0.5, app))
        assertWhole(app)
        attachScreenshot(app, "chat-full-screen")
        app.typeKey("f", modifierFlags: .function)
        XCTAssertTrue(poll { abs(chatWidth(app) - small) < 3 })
    }

    /// The text stays while the edge moves, and in the sheet of a smaller window.
    @MainActor
    func testUnsentTextStaysWhileChatChangesItsWidth() throws {
        let app = launch()
        size(app, CGSize(width: 1440, height: 850))
        openChat("th1", in: app)
        keepsShare(app)
        edge(app).doubleClick()
        let chat = app.descendants(matching: .any)["chat.field"].firstMatch
        let page = app.descendants(matching: .any)["thread.field"].firstMatch
        page.click()
        page.typeText("About the page")
        // The page goes from its wide to its narrow layout; its field keeps the keyboard.
        drag(app, by: 180)
        drag(app, by: -300)
        app.typeText(", whole")
        XCTAssertEqual(page.value as? String, "About the page, whole")
        chat.click()
        chat.typeText("To its agent")
        drag(app, by: 200)
        app.typeText(", whole")
        XCTAssertEqual(chat.value as? String, "To its agent, whole")

        resizeWindow(app, to: CGSize(width: 1100, height: 700))
        XCTAssertTrue(edge(app).exists, "the smallest window with the column")
        XCTAssertFalse(app.sheets.firstMatch.exists)
        assertWhole(app)
        attachScreenshot(app, "chat-1100")
        resizeWindow(app, to: CGSize(width: 900, height: 700))
        XCTAssertTrue(waitForGone(edge(app)))
        XCTAssertFalse(app.sheets.firstMatch.exists, "no sheet the user did not ask for")
        app.buttons["thread.chat"].click()
        XCTAssertTrue(app.sheets.firstMatch.waitForExistence(timeout: 5))
        XCTAssertEqual(app.sheets.descendants(matching: .any)["chat.field"].firstMatch.value as? String, "To its agent, whole")
        attachScreenshot(app, "chat-sheet")
        resizeWindow(app, to: CGSize(width: 1440, height: 850))
        XCTAssertTrue(waitForGone(app.sheets.firstMatch))
        XCTAssertEqual(chat.value as? String, "To its agent, whole")
        XCTAssertTrue(edge(app).exists)
    }

    /// A drag leaves a reader of older messages where they are, and one at the end at the end.
    @MainActor
    func testALongChatKeepsItsPlaceWhileItsWidthChanges() throws {
        let app = launch("-demo-history")
        size(app, CGSize(width: 1440, height: 850))
        openChat("th1", in: app)
        keepsShare(app)
        edge(app).doubleClick()
        // In the last lines of the last report.
        let last = app.staticTexts.matching(NSPredicate(format: "value CONTAINS 'RETRIES=30'")).firstMatch
        XCTAssertTrue(waitForShown(last, app), "Chat opens at its end")
        for by in [-150.0, 250, -200] {
            drag(app, by: by)
            XCTAssertTrue(waitForShown(last, app), "still at the end after \(by)")
        }
        attachScreenshot(app, "long-chat-end")

        // Not the list itself: finding an element with so many rows takes minutes.
        let above = edge(app).coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).withOffset(CGVector(dx: 200, dy: 0))
        for _ in 0..<6 { above.scroll(byDeltaX: 0, deltaY: 1000) }
        let read = try XCTUnwrap((22...30).reversed().first { shown(message($0, app), app) }, "a message is on screen")
        attachScreenshot(app, "long-chat-before")
        for by in [-150.0, 250, -200] {
            drag(app, by: by)
            XCTAssertTrue(waitForShown(message(read, app), app), "message \(read) is still there after \(by)")
        }
        attachScreenshot(app, "long-chat-after")
    }

    // MARK: Parts

    @MainActor
    private func openChat(_ thread: String, in app: XCUIApplication) {
        openThread(thread, in: app)
        showChat(app)
        XCTAssertTrue(edge(app).waitForExistence(timeout: 10))
    }

    @MainActor
    private func edge(_ app: XCUIApplication) -> XCUIElement { app.descendants(matching: .any)["thread.chat.edge"].firstMatch }

    @MainActor
    private func pageLeft(_ app: XCUIApplication) -> CGFloat { app.staticTexts["thread.title"].frame.minX - 18 }

    @MainActor
    private func chatWidth(_ app: XCUIApplication) -> CGFloat { app.windows.firstMatch.frame.maxX - edge(app).frame.midX }

    @MainActor
    private func share(_ app: XCUIApplication) -> Double {
        chatWidth(app) / (app.windows.firstMatch.frame.maxX - pageLeft(app))
    }

    @MainActor
    private func waitForShare(_ share: Double, _ app: XCUIApplication) -> Bool {
        poll { abs(self.share(app) - share) < 0.01 }
    }

    @MainActor
    private func drag(_ app: XCUIApplication, by dx: CGFloat) {
        let from = edge(app).coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        from.press(forDuration: 0.1, thenDragTo: from.withOffset(CGVector(dx: dx, dy: 0)), withVelocity: 400, thenHoldForDuration: 0.1)
    }

    /// The controls of the page are inside it, and Chat's inside Chat.
    @MainActor
    private func assertWhole(_ app: XCUIApplication, line: UInt = #line) {
        let x = edge(app).frame.midX, window = app.windows.firstMatch.frame
        for id in ["thread.title", "thread.chat", "thread.more", "thread.field", "thread.files.all"] {
            let f = app.descendants(matching: .any)[id].firstMatch.frame
            XCTAssertTrue(f.minX >= pageLeft(app) && f.maxX <= x, "\(id) \(f), edge \(x)", line: line)
        }
        for id in ["chat.field", "chat.send", "thread.chat.close"] {
            let f = app.descendants(matching: .any)[id].firstMatch.frame
            XCTAssertTrue(f.minX >= x && f.maxX <= window.maxX, "\(id) \(f), edge \(x)", line: line)
        }
    }

    /// The first line of the user's message of a round in the long demo.
    @MainActor
    private func message(_ round: Int, _ app: XCUIApplication) -> XCUIElement {
        app.staticTexts.matching(NSPredicate(format: "identifier == 'chat.user' AND value BEGINSWITH %@", "Round \(round) of")).firstMatch
    }

    @MainActor
    private func shown(_ e: XCUIElement, _ app: XCUIApplication) -> Bool {
        // One read: a row off the screen can go between `exists` and `frame`.
        guard e.exists, let f = try? e.snapshot().frame else { return false }
        // Between Chat's heading and its field.
        let window = app.windows.firstMatch.frame
        return f.maxY > window.minY + 100 && f.minY < window.maxY - 90
    }

    @MainActor
    private func waitForShown(_ e: XCUIElement, _ app: XCUIApplication) -> Bool {
        poll { shown(e, app) }
    }

    /// An `XCTWaiter` with a block predicate stops for good when the block looks for an element.
    @MainActor
    private func poll(_ met: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(8)
        while !met() {
            guard Date() < end else { return false }
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
        return true
    }

    /// The app keeps the width and the window's size, so what was there comes back after the test.
    @MainActor
    private func keepsShare(_ app: XCUIApplication) {
        let first = share(app)
        addTeardownBlock { @MainActor [self] in
            guard edge(app).exists else { return }
            drag(app, by: (share(app) - first) * (app.windows.firstMatch.frame.maxX - pageLeft(app)))
        }
    }

    @MainActor
    private func size(_ app: XCUIApplication, _ size: CGSize) {
        let first = app.windows.firstMatch.frame.size
        addTeardownBlock { @MainActor [self] in resizeWindow(app, to: first) }
        resizeWindow(app, to: size)
    }

    @MainActor
    private func resizeWindow(_ app: XCUIApplication, to size: CGSize) { resize(app.windows.firstMatch, to: size) }
}
