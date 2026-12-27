import XCTest

/// Images and files in a message (ADR 0133, 0136), against the demo.
extension NextTests {
    /// From the field's Paste menu and from a keyboard; both show over the field, and go with the text.
    @MainActor
    func testPastedImagesGoWithTheMessage() throws {
        let app = launch()
        let field = openThreadChat("th1", in: app)
        field.typeText("The button is cut off")
        UIPasteboard.general.image = picture()
        pasteFromMenu(field, app)
        XCTAssertTrue(image(0, app).waitForExistence(timeout: 10))
        app.typeKey("v", modifierFlags: .command)
        XCTAssertTrue(image(1, app).waitForExistence(timeout: 10))
        keep(app, "chat-images")
        app.buttons["image.remove.1"].tap()
        XCTAssertTrue(waitForGone(image(1, app)))
        app.buttons["chat.send"].tap()
        let sent = app.staticTexts.matching(NSPredicate(
            format: "identifier == 'chat.user' AND label CONTAINS %@", "The button is cut off\n\nImage: .muxa/uploads/"))
        XCTAssertTrue(sent.firstMatch.waitForExistence(timeout: 10))
        XCTAssertTrue(waitForGone(image(0, app)))
        XCTAssertEqual(sent.count, 1)
        keep(app, "chat-images-sent")
    }

    /// A PDF copied in Files goes with the text, named as a file.
    @MainActor
    func testACopiedFileGoesWithTheMessage() throws {
        let app = launch()
        let field = openThreadChat("th1", in: app)
        field.typeText("Read this")
        let pdf = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 200, height: 200)).pdfData { $0.beginPage() }
        let copied = NSItemProvider()
        copied.suggestedName = "Q4 report"
        copied.registerDataRepresentation(forTypeIdentifier: "com.adobe.pdf", visibility: .all) { done in
            done(pdf, nil)
            return nil
        }
        UIPasteboard.general.itemProviders = [copied]
        pasteFromMenu(field, app)
        XCTAssertTrue(image(0, app).waitForExistence(timeout: 10))
        XCTAssertTrue(image(0, app).label.contains(".pdf, "), image(0, app).label)
        keep(app, "chat-file")
        app.buttons["chat.send"].tap()
        let sent = app.staticTexts.matching(NSPredicate(
            format: "identifier == 'chat.user' AND label CONTAINS %@", "Read this\n\nFile: .muxa/uploads/")).firstMatch
        XCTAssertTrue(sent.waitForExistence(timeout: 10))
        XCTAssertTrue(sent.label.hasSuffix(".pdf"), sent.label)
        XCTAssertTrue(waitForGone(image(0, app)))
    }

    /// The button offers the photos, the files, and what is on the clipboard.
    @MainActor
    func testTheAttachButtonOffersPhotosAndFiles() throws {
        let app = launch()
        _ = openThreadChat("th1", in: app)
        UIPasteboard.general.image = picture()
        // The Thread's own field is under the Chat.
        let attach = app.buttons.matching(identifier: "image.add").allElementsBoundByIndex.last { $0.isHittable }
        try XCTUnwrap(attach).tap()
        XCTAssertTrue(app.buttons["image.add.photos"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["image.add.files"].exists)
        XCTAssertTrue(app.buttons["image.add.paste"].exists)
        keep(app, "attach-menu")
        app.buttons["image.add.files"].tap()
        XCTAssertTrue(app.navigationBars.buttons["Cancel"].firstMatch.waitForExistence(timeout: 15))
    }

    /// An office app puts a picture beside copied text: the text pastes, as before.
    @MainActor
    func testTextPastesOverItsPicture() throws {
        let app = launch()
        let field = openThreadChat("th1", in: app)
        UIPasteboard.general.items = [["public.utf8-plain-text": "12 passed", "public.png": picture().pngData()!]]
        pasteFromMenu(field, app)
        XCTAssertTrue(waitFor(field, valueContaining: "12 passed"))
        XCTAssertFalse(image(0, app).exists)
    }

    /// The Thread's own field takes one too, and the image alone asks for changes.
    @MainActor
    func testAnImageGoesWithRequestedChanges() throws {
        let app = launch()
        showWork(app)
        openThread("th1", in: app)
        let field = app.descendants(matching: .any)["thread.field"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap()
        UIPasteboard.general.image = picture()
        pasteFromMenu(field, app)
        XCTAssertTrue(image(0, app).waitForExistence(timeout: 10))
        keep(app, "thread-image")
        app.buttons["thread.send"].tap()
        XCTAssertTrue(waitForGone(app.descendants(matching: .any)["thread.wait.d1"]))
        XCTAssertTrue(waitForGone(image(0, app)))
    }

    /// A message to the Bot without a place (ADR 0134): the image waits with it until the user picks.
    @MainActor
    func testAnImageGoesToTheBotOncePlaced() throws {
        let app = launch()
        showWork(app)
        let field = app.descendants(matching: .any)["work.field"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap()
        field.typeText("Tidy up somewhere")
        UIPasteboard.general.image = picture()
        pasteFromMenu(field, app)
        XCTAssertTrue(image(0, app).waitForExistence(timeout: 10))
        keep(app, "bot-image")
        app.buttons["work.send"].tap()
        XCTAssertTrue(waitForGone(image(0, app)))
        XCTAssertTrue(app.staticTexts["Tidy up somewhere · 1 image"].waitForExistence(timeout: 10))
        keep(app, "bot-image-waits")
        app.buttons["filing.choice.app"].firstMatch.tap()
        let open = app.buttons["work.chat"].firstMatch
        XCTAssertTrue(open.waitForExistence(timeout: 10))
        open.tap()
        let sent = app.staticTexts.matching(NSPredicate(
            format: "identifier == 'chat.user' AND label CONTAINS %@", "Tidy up somewhere\n\nImage: .muxa/uploads/"))
        XCTAssertTrue(sent.firstMatch.waitForExistence(timeout: 10))
        keep(app, "bot-image-sent")
    }

    @MainActor
    private func openThreadChat(_ id: String, in app: XCUIApplication) -> XCUIElement {
        showWork(app)
        openThread(id, in: app)
        app.buttons["thread.chat"].tap()
        let field = app.textViews["chat.field"]
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap()
        return field
    }

    @MainActor
    private func pasteFromMenu(_ field: XCUIElement, _ app: XCUIApplication) {
        let paste = app.menuItems["Paste"].firstMatch
        for _ in 0..<3 where !paste.exists {
            field.press(forDuration: 1.2)
            _ = paste.waitForExistence(timeout: 3)
        }
        paste.tap()
    }

    @MainActor
    private func image(_ n: Int, _ app: XCUIApplication) -> XCUIElement { app.descendants(matching: .any)["image.\(n)"].firstMatch }

    private func picture() -> UIImage {
        UIGraphicsImageRenderer(size: CGSize(width: 120, height: 80)).image { c in
            UIColor.systemTeal.setFill()
            c.fill(CGRect(x: 0, y: 0, width: 60, height: 80))
            UIColor.systemOrange.setFill()
            c.fill(CGRect(x: 60, y: 0, width: 60, height: 80))
        }
    }
}
