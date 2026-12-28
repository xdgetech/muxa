import XCTest

/// An open output and the Reader over a Thread are almost as large as the window (ADR 0132).
extension MacNextTests {
    /// At the smallest window, and larger and smaller again while the output is open.
    @MainActor
    func testAnOutputKeepsTheSizeOfTheWindow() throws {
        let app = launch()
        let window = app.windows.firstMatch
        restoreSize(of: window)
        resize(window, to: CGSize(width: 960, height: 600))
        openThread("th1", in: app)
        let page = app.scrollViews.containing(.any, identifier: "thread.title").firstMatch
        let tile = app.buttons["thread.output.PLAN.md"]
        XCTAssertTrue(tile.waitForExistence(timeout: 10))
        page.scroll(byDeltaX: 0, deltaY: -60)
        let place = tile.frame
        tile.click()
        assertSheetFills(window, in: app, with: ["output.close", "output.next", "thread.field", "detail.main"])
        // 720×480 is the smallest main window.
        for size in [CGSize(width: 1300, height: 850), CGSize(width: 720, height: 480), CGSize(width: 960, height: 600)] {
            resize(window, to: size)
            XCTAssertEqual(window.frame.width, size.width, accuracy: 4)
            assertSheetFills(window, in: app, with: ["output.close", "output.next", "thread.field", "detail.main"])
            attachScreenshot(app, "output-\(Int(size.width))")
        }
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(waitForGone(app.staticTexts["output.title"]))
        XCTAssertEqual(tile.frame.minY, place.minY, accuracy: 2, "the page is where it was")
    }

    @MainActor
    func testTheReaderOverAThreadKeepsTheSizeOfTheWindow() throws {
        let app = launch()
        let window = app.windows.firstMatch
        restoreSize(of: window)
        resize(window, to: CGSize(width: 960, height: 600))
        openThread("th1", in: app)
        app.buttons["thread.files.all"].click()
        assertSheetFills(window, in: app, with: ["detail.reader.done", "reader.file.PLAN.md"])
        resize(window, to: CGSize(width: 1300, height: 850))
        assertSheetFills(window, in: app, with: ["detail.reader.done", "reader.file.PLAN.md"])
        attachScreenshot(app, "reader-1300")
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(waitForGone(app.buttons["detail.reader.done"]))
    }

    @MainActor
    func testAnOutputFillsAFullScreenWindow() throws {
        let app = launch()
        let window = app.windows.firstMatch
        let before = window.frame.width
        app.typeKey("f", modifierFlags: .function)
        let grown = NSPredicate { _, _ in window.frame.width > before }
        XCTAssertEqual(XCTWaiter().wait(for: [expectation(for: grown, evaluatedWith: nil)], timeout: 10), .completed)
        openThread("th1", in: app)
        app.buttons["thread.output.PLAN.md"].click()
        assertSheetFills(window, in: app, with: ["output.close", "thread.field", "detail.main"])
        app.buttons["output.close"].click()
        XCTAssertTrue(waitForGone(app.staticTexts["output.title"]))
        app.typeKey("f", modifierFlags: .function)
        let back = NSPredicate { _, _ in window.frame.width == before }
        XCTAssertEqual(XCTWaiter().wait(for: [expectation(for: back, evaluatedWith: nil)], timeout: 10), .completed)
    }

    /// The sheet leaves a thin edge of the window, and the controls are whole inside it.
    @MainActor
    private func assertSheetFills(_ window: XCUIElement, in app: XCUIApplication, with ids: [String], line: UInt = #line) {
        let sheet = app.sheets.firstMatch
        XCTAssertTrue(sheet.waitForExistence(timeout: 5), line: line)
        let fills = NSPredicate { _, _ in
            let (w, s) = (window.frame, sheet.frame)
            return w.contains(s) && s.width >= w.width - 60 && s.height >= w.height - 60
        }
        XCTAssertEqual(XCTWaiter().wait(for: [expectation(for: fills, evaluatedWith: nil)], timeout: 5), .completed,
                       "window \(window.frame), sheet \(sheet.frame)", line: line)
        for id in ids {
            let control = sheet.descendants(matching: .any)[id].firstMatch
            XCTAssertTrue(control.waitForExistence(timeout: 5), id, line: line)
            XCTAssertTrue(sheet.frame.contains(control.frame), "\(id) \(control.frame) in \(sheet.frame)", line: line)
        }
    }

    /// The app keeps its window's size, so the next test would start with this one's, also after a failure.
    @MainActor
    private func restoreSize(of window: XCUIElement) {
        let first = window.frame.size
        addTeardownBlock { @MainActor [self] in resize(window, to: first) }
    }

    /// Drags the window's corners, as the user does.
    @MainActor
    private func resize(_ window: XCUIElement, to size: CGSize) {
        func corner(_ x: CGFloat, _ y: CGFloat) -> XCUICoordinate { window.coordinate(withNormalizedOffset: CGVector(dx: x, dy: y)) }
        let start = window.frame
        let topLeft = corner(0, 0).withOffset(CGVector(dx: 1, dy: 1))
        topLeft.press(forDuration: 0.2, thenDragTo: topLeft.withOffset(CGVector(dx: 20 - start.minX, dy: 50 - start.minY)))
        // A drag that begins beside the thin edge moves nothing.
        for inset in [1.0, 2, 3, 1] {
            let now = window.frame.size
            if abs(now.width - size.width) < 4, abs(now.height - size.height) < 40 { return }
            let end = corner(1, 1).withOffset(CGVector(dx: -inset, dy: -inset))
            end.press(forDuration: 0.2, thenDragTo: end.withOffset(CGVector(dx: size.width - now.width, dy: size.height - now.height)))
        }
    }
}
