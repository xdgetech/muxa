import AppKit
import XCTest

/// Images in a message (ADR 0132), against the demo. Each test puts the clipboard back.
extension MacNextTests {
    /// Two screenshots: they show over the field, one is taken out, and the rest goes with the text.
    @MainActor
    func testPastedImagesGoWithTheMessage() throws {
        keepClipboard()
        let app = launch()
        let field = openThreadChat("th1", in: app)
        field.typeText("The button is cut off")
        copyImage()
        app.typeKey("v", modifierFlags: .command)
        XCTAssertTrue(image(0, app).waitForExistence(timeout: 5))
        app.typeKey("v", modifierFlags: .command)
        XCTAssertTrue(image(1, app).waitForExistence(timeout: 5))
        attach(app, "chat-images")
        app.buttons["image.remove.1"].firstMatch.click()
        XCTAssertTrue(waitForGone(image(1, app)))
        XCTAssertEqual(said(app).count, 1, "a paste alone sends nothing")
        app.buttons["chat.send"].click()
        let sent = said(app, containing: "The button is cut off\n\nImage: .muxa/uploads/image-")
        XCTAssertTrue(sent.firstMatch.waitForExistence(timeout: 10))
        XCTAssertTrue(waitForGone(image(0, app)))
        XCTAssertEqual(sent.count, 1)
        attach(app, "chat-images-sent")
    }

    /// A file copied in Finder has its name beside it, and goes without a text.
    @MainActor
    func testACopiedImageFileGoesAlone() throws {
        keepClipboard()
        let file = FileManager.default.temporaryDirectory.appending(path: "Screenshot 1\u{202F}PM.png")
        try png().write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let app = launch()
        _ = openThreadChat("th1", in: app)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects([file as NSURL])
        app.typeKey("v", modifierFlags: .command)
        XCTAssertTrue(image(0, app).waitForExistence(timeout: 5))
        app.buttons["chat.send"].click()
        XCTAssertTrue(said(app, containing: "Image: .muxa/uploads/Screenshot-1-PM.png").firstMatch.waitForExistence(timeout: 10))
    }

    @MainActor
    func testTextPastesAsBefore() throws {
        keepClipboard()
        let app = launch()
        let field = openThreadChat("th1", in: app)
        // As an office app copies a cell: the text, and a picture of it.
        copyImage(with: "12 passed")
        app.typeKey("v", modifierFlags: .command)
        XCTAssertTrue(waitFor(field, valueContaining: "12 passed"))
        XCTAssertFalse(image(0, app).exists)
    }

    /// The host refuses a message while the agent waits on a choice: the text and the image stay.
    @MainActor
    func testAMessageThatDidNotGoKeepsItsImage() throws {
        keepClipboard()
        let app = launch()
        let field = openThreadChat("th2", in: app)
        field.typeText("Look at this")
        copyImage()
        app.typeKey("v", modifierFlags: .command)
        XCTAssertTrue(image(0, app).waitForExistence(timeout: 5))
        app.buttons["chat.send"].click()
        let why = app.staticTexts.containing(NSPredicate(format: "value CONTAINS 'waits on a choice'")).firstMatch
        XCTAssertTrue(why.waitForExistence(timeout: 10))
        XCTAssertTrue(image(0, app).exists)
        XCTAssertTrue(waitFor(field, valueContaining: "Look at this"))
        attach(app, "chat-images-refused")
    }

    /// A review's field takes one too; the Bot's says that it cannot.
    @MainActor
    func testAnImageGoesWithRequestedChangesButNotToTheBot() throws {
        keepClipboard()
        let app = launch()
        openThreadPage("th1", in: app)
        let field = app.descendants(matching: .any)["thread.field"].firstMatch
        field.click()
        copyImage()
        app.typeKey("v", modifierFlags: .command)
        XCTAssertTrue(image(0, app).waitForExistence(timeout: 5))
        attach(app, "thread-image")
        app.buttons["thread.send"].firstMatch.click()
        XCTAssertTrue(waitForGone(app.staticTexts["thread.waits"]))
        XCTAssertTrue(waitForGone(image(0, app)))
        app.descendants(matching: .any)["work.field"].firstMatch.click()
        app.typeKey("v", modifierFlags: .command)
        XCTAssertTrue(app.staticTexts["image.error"].waitForExistence(timeout: 5))
        XCTAssertFalse(image(0, app).exists)
        attach(app, "bot-image-refused")
    }

    /// Focus's Chat is the same field.
    @MainActor
    func testAnImageGoesFromFocusChat() throws {
        keepClipboard()
        let app = launch()
        openThreadPage("th1", in: app)
        app.buttons["thread.opentask"].click()
        XCTAssertTrue(app.descendants(matching: .any)["focus.pane"].waitForExistence(timeout: 10))
        let field = app.descendants(matching: .any)["chat.field"].firstMatch
        if !field.waitForExistence(timeout: 2) { app.typeKey("c", modifierFlags: [.command, .shift]) }
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.click()
        copyImage()
        app.typeKey("v", modifierFlags: .command)
        XCTAssertTrue(image(0, app).waitForExistence(timeout: 5))
        app.typeKey("c", modifierFlags: [.command, .shift])
        XCTAssertTrue(waitForGone(field))
        app.typeKey("c", modifierFlags: [.command, .shift])
        XCTAssertTrue(image(0, app).waitForExistence(timeout: 5), "it stays with the draft over a look at the terminal")
        app.buttons["chat.send"].click()
        XCTAssertTrue(said(app, containing: "Image: .muxa/uploads/image-").firstMatch.waitForExistence(timeout: 10))
    }

    @MainActor
    private func openThreadPage(_ id: String, in app: XCUIApplication) {
        app.buttons["mode.work"].click()
        let row = app.buttons["work.thread.\(id)"]
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.click()
        XCTAssertTrue(app.staticTexts["thread.title"].waitForExistence(timeout: 10))
    }

    @MainActor
    private func openThreadChat(_ id: String, in app: XCUIApplication) -> XCUIElement {
        openThreadPage(id, in: app)
        app.buttons["thread.chat"].click()
        let field = app.descendants(matching: .any)["chat.field"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.click()
        return field
    }

    @MainActor
    private func image(_ n: Int, _ app: XCUIApplication) -> XCUIElement { app.descendants(matching: .any)["image.\(n)"].firstMatch }

    @MainActor
    private func said(_ app: XCUIApplication, containing text: String = "") -> XCUIElementQuery {
        let all = app.staticTexts.matching(identifier: "chat.user")
        return text.isEmpty ? all : all.matching(NSPredicate(format: "value CONTAINS %@", text))
    }

    private func copyImage(with text: String? = nil) {
        let board = NSPasteboard.general
        board.clearContents()
        board.setData(png(), forType: .png)
        if let text { board.setString(text, forType: .string) }
    }

    private func png() -> Data {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 120, pixelsHigh: 80, bitsPerSample: 8, samplesPerPixel: 4,
                                   hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        let (left, right) = (NSColor(deviceRed: 0.2, green: 0.7, blue: 0.7, alpha: 1), NSColor(deviceRed: 1, green: 0.6, blue: 0.1, alpha: 1))
        for x in 0..<120 { for y in 0..<80 { rep.setColor(x < 60 ? left : right, atX: x, y: y) } }
        return rep.representation(using: .png, properties: [:])!
    }

    /// The tests use the clipboard of whoever runs them.
    private func keepClipboard() {
        let kept = (NSPasteboard.general.pasteboardItems ?? []).map { item in
            item.types.compactMap { type in item.data(forType: type).map { (type, $0) } }
        }
        addTeardownBlock {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.writeObjects(kept.map { types in
                let item = NSPasteboardItem()
                for (type, data) in types { item.setData(data, forType: type) }
                return item
            })
        }
    }

    @MainActor
    private func attach(_ app: XCUIApplication, _ name: String) {
        let shot = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }
}
