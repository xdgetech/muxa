import AppKit
import XCTest

/// Images and files in a message (ADR 0133, 0136), against the demo. Each test puts the clipboard back.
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

    /// Files of other types copied in Finder, beside an image; a folder is refused.
    @MainActor
    func testCopiedFilesGoWithTheMessage() throws {
        keepClipboard()
        let app = launch()
        let field = openThreadChat("th1", in: app)
        field.typeText("Read these")
        try copyFiles(["Q4 report.pdf": Data("%PDF-1.4".utf8), "shot.png": png(), "server.log": Data(repeating: 65, count: 20_000)])
        app.typeKey("v", modifierFlags: .command)
        XCTAssertTrue(image(2, app).waitForExistence(timeout: 5))
        let pdf = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Q4-report.pdf, '")).firstMatch
        XCTAssertTrue(pdf.exists, "a file shows its name and size")
        attach(app, "chat-files")
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects([FileManager.default.temporaryDirectory as NSURL])
        app.typeKey("v", modifierFlags: .command)
        let why = app.staticTexts["image.error"]
        XCTAssertTrue(why.waitForExistence(timeout: 5))
        XCTAssertTrue((why.value as? String ?? "").contains("is a folder"))
        XCTAssertFalse(image(3, app).exists)
        app.buttons["chat.send"].click()
        let sent = said(app, containing: "Read these\n\n").firstMatch
        XCTAssertTrue(sent.waitForExistence(timeout: 10))
        let text = sent.value as? String ?? ""
        for line in ["File: .muxa/uploads/Q4-report.pdf", "Image: .muxa/uploads/shot.png", "File: .muxa/uploads/server.log"] {
            XCTAssertTrue(text.contains(line), text)
        }
        XCTAssertTrue(waitForGone(image(0, app)))
        attach(app, "chat-files-sent")
    }

    /// A file waits with a message to the Bot as an image does.
    @MainActor
    func testAFileGoesToTheBotOncePlaced() throws {
        keepClipboard()
        let app = launch()
        app.buttons["mode.work"].click()
        let field = app.descendants(matching: .any)["work.field"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.click()
        field.typeText("Tidy up somewhere")
        try copyFiles(["spec.pdf": Data("%PDF-1.4".utf8)])
        app.typeKey("v", modifierFlags: .command)
        XCTAssertTrue(image(0, app).waitForExistence(timeout: 5))
        attach(app, "bot-file")
        app.buttons["work.send"].firstMatch.click()
        let waits = app.staticTexts.matching(NSPredicate(format: "value == 'Tidy up somewhere · 1 file'")).firstMatch
        XCTAssertTrue(waits.waitForExistence(timeout: 10))
        app.buttons["filing.choice.app"].firstMatch.click()
        let open = app.buttons["work.chat"].firstMatch
        XCTAssertTrue(open.waitForExistence(timeout: 10))
        open.click()
        XCTAssertTrue(said(app, containing: "Tidy up somewhere\n\nFile: .muxa/uploads/spec").firstMatch.waitForExistence(timeout: 10))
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

    /// A review's field takes one too.
    @MainActor
    func testAnImageGoesWithRequestedChanges() throws {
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
    }

    /// A message to the Bot without a place (ADR 0134): the image waits with it, and the Bot's Chat shows both.
    @MainActor
    func testAnImageGoesToTheBotOncePlaced() throws {
        keepClipboard()
        let app = launch()
        app.buttons["mode.work"].click()
        let field = app.descendants(matching: .any)["work.field"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.click()
        field.typeText("Tidy up somewhere")
        copyImage()
        app.typeKey("v", modifierFlags: .command)
        XCTAssertTrue(image(0, app).waitForExistence(timeout: 5))
        attach(app, "bot-image")
        app.buttons["work.send"].firstMatch.click()
        XCTAssertTrue(waitForGone(image(0, app)))
        let waits = app.staticTexts.matching(NSPredicate(format: "value == 'Tidy up somewhere · 1 image'")).firstMatch
        XCTAssertTrue(waits.waitForExistence(timeout: 10))
        attach(app, "bot-image-waits")
        app.buttons["filing.choice.app"].firstMatch.click()
        let open = app.buttons["work.chat"].firstMatch
        XCTAssertTrue(open.waitForExistence(timeout: 10))
        open.click()
        let sent = said(app, containing: "Tidy up somewhere\n\nImage: .muxa/uploads/image-").firstMatch
        XCTAssertTrue(sent.waitForExistence(timeout: 10))
        attach(app, "bot-image-sent")

        // The Bot's Chat takes one too, without a text.
        app.descendants(matching: .any)["chat.field"].firstMatch.click()
        app.typeKey("v", modifierFlags: .command)
        XCTAssertTrue(image(0, app).waitForExistence(timeout: 5))
        app.buttons["chat.send"].firstMatch.click()
        XCTAssertTrue(waitForGone(image(0, app)))
        XCTAssertTrue(said(app, containing: "Image: .muxa/uploads/image-").element(boundBy: 1).waitForExistence(timeout: 10))
    }

    /// A Thread's field that answers a plan writes to the Bot, with the image.
    @MainActor
    func testAnImageGoesWithAChangeToAPlan() throws {
        keepClipboard()
        let app = launch()
        app.buttons["mode.work"].click()
        let field = app.descendants(matching: .any)["work.field"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.click()
        field.typeText("Plan the passkey login")
        app.buttons["work.send"].firstMatch.click()
        openThreadPage("th4", in: app)
        let answer = app.descendants(matching: .any)["thread.field"].firstMatch
        XCTAssertTrue(answer.waitForExistence(timeout: 10))
        answer.click()
        answer.typeText("Like this")
        copyImage()
        app.typeKey("v", modifierFlags: .command)
        XCTAssertTrue(image(0, app).waitForExistence(timeout: 5))
        attach(app, "plan-image")
        app.buttons["thread.send"].firstMatch.click()
        XCTAssertTrue(waitForGone(image(0, app)))
        let changed = app.staticTexts.matching(NSPredicate(format: "value CONTAINS 'Image: .muxa/uploads/image-'")).firstMatch
        XCTAssertTrue(changed.waitForExistence(timeout: 10))
        attach(app, "plan-image-sent")
    }

    /// A host before ADR 0134 is said to take none, and the text still goes.
    @MainActor
    func testAnOldHostSaysThatTheBotTakesNoImage() throws {
        keepClipboard()
        let app = launch("-demo-old")
        app.buttons["mode.work"].click()
        let field = app.descendants(matching: .any)["work.field"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.click()
        copyImage()
        app.typeKey("v", modifierFlags: .command)
        XCTAssertTrue(app.staticTexts["image.error"].waitForExistence(timeout: 5))
        XCTAssertFalse(image(0, app).exists)
        attach(app, "bot-image-old-host")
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

    /// As Finder copies them.
    private func copyFiles(_ files: [String: Data]) throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let urls = try files.map { name, data in
            let url = folder.appending(path: name)
            try data.write(to: url)
            return url as NSURL
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects(urls)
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
