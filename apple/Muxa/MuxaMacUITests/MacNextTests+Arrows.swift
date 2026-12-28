import XCTest

/// `←` and `→` show the previous and next file, whatever has the keyboard but a text.
extension MacNextTests {
    /// Every kind of output, there and back, without a click.
    @MainActor
    func testTheArrowKeysMoveThroughTheOutputs() throws {
        let app = openOutput("PLAN.md")
        attachScreenshot(app, "arrows-markdown")
        press(.leftArrow, in: app)
        XCTAssertTrue(shows("PLAN.md", in: app), "nothing is before the first")
        press(.rightArrow, in: app)
        XCTAssertTrue(shows("login.png", in: app))
        XCTAssertTrue(app.descendants(matching: .any)["output.image"].firstMatch.waitForExistence(timeout: 5))
        attachScreenshot(app, "arrows-image")
        press(.rightArrow, in: app)
        XCTAssertTrue(shows("login.html", in: app))
        XCTAssertTrue(app.webViews.staticTexts["Stay signed in"].firstMatch.waitForExistence(timeout: 5))
        attachScreenshot(app, "arrows-html")
        press(.rightArrow, in: app)
        XCTAssertTrue(shows("test-results.txt", in: app))
        XCTAssertTrue(app.webViews.staticTexts.containing(NSPredicate(format: "value CONTAINS '12 passed'")).firstMatch.waitForExistence(timeout: 5))
        attachScreenshot(app, "arrows-text")
        press(.rightArrow, in: app)
        XCTAssertTrue(shows("test-results.txt", in: app), "nothing is after the last")
        for name in ["login.html", "login.png", "PLAN.md"] {
            press(.leftArrow, in: app)
            XCTAssertTrue(shows(name, in: app), name)
        }
    }

    /// Keys faster than the files load: the name and the content are of one file.
    @MainActor
    func testFastArrowKeysEndOnTheRightContent() throws {
        let app = openOutput("PLAN.md")
        let results = app.webViews.staticTexts.containing(NSPredicate(format: "value CONTAINS '12 passed'")).firstMatch
        for _ in 0..<3 {
            for _ in 0..<5 { app.typeKey(.rightArrow, modifierFlags: []) }
            XCTAssertTrue(shows("test-results.txt", in: app))
            XCTAssertTrue(results.waitForExistence(timeout: 5))
            for _ in 0..<5 { app.typeKey(.leftArrow, modifierFlags: []) }
            XCTAssertTrue(shows("PLAN.md", in: app))
            XCTAssertTrue(app.webViews.staticTexts["Plan"].firstMatch.waitForExistence(timeout: 5))
            XCTAssertFalse(results.exists)
        }
    }

    /// A click gives the page the keyboard; its input keeps the arrows, the rest of it does not.
    @MainActor
    func testTheArrowKeysMoveAfterAClickInThePage() throws {
        let app = openOutput("PLAN.md")
        app.webViews.firstMatch.click()
        press(.rightArrow, in: app)
        XCTAssertTrue(shows("login.png", in: app))
        press(.rightArrow, in: app)
        XCTAssertTrue(app.webViews.staticTexts["Stay signed in"].firstMatch.waitForExistence(timeout: 5))
        let input = app.webViews.textFields.firstMatch
        input.click()
        app.typeKey(.rightArrow, modifierFlags: .command)
        app.typeKey(.leftArrow, modifierFlags: [])
        app.typeText("X")
        XCTAssertTrue(waitFor(input, valueContaining: "anna@example.coXm"))
        XCTAssertTrue(shows("login.html", in: app))
        app.webViews.staticTexts["Stay signed in"].firstMatch.click()
        press(.rightArrow, in: app)
        XCTAssertTrue(shows("test-results.txt", in: app))
    }

    /// The field under the output keeps the arrows, also with text in it.
    @MainActor
    func testTheArrowKeysStayInTheFieldUnderAnOutput() throws {
        let app = openOutput("screenshots/login.png")
        let field = app.sheets.descendants(matching: .any)["thread.field"].firstMatch
        field.click()
        app.typeText("ac")
        app.typeKey(.leftArrow, modifierFlags: [])
        app.typeText("b")
        XCTAssertTrue(waitFor(field, valueContaining: "abc"))
        app.typeKey(.rightArrow, modifierFlags: [])
        app.typeKey(.rightArrow, modifierFlags: [])
        XCTAssertTrue(shows("login.png", in: app))
        attachScreenshot(app, "arrows-field")
    }

    /// Documents step in the list's order, by folder; a page with its own arrow keys keeps them once clicked.
    @MainActor
    func testTheArrowKeysMoveThroughTheReadersDocuments() throws {
        let app = launch()
        app.descendants(matching: .any)["needsyou.t2"].click()
        XCTAssertTrue(app.descendants(matching: .any)["focus.pane"].waitForExistence(timeout: 10))
        app.typeKey("r", modifierFlags: [.command, .shift])
        let plan = app.descendants(matching: .any)["reader.file.PLAN.md"]
        XCTAssertTrue(plan.waitForExistence(timeout: 10))
        plan.click()
        let title = app.staticTexts["reader.title"]
        for name in ["TASK.md", "report.md", "login.html", "slides.html"] {
            press(.rightArrow, in: app)
            XCTAssertTrue(waitFor(title, valueContaining: name), name)
        }
        let slide = app.webViews.staticTexts["Slide 1"].firstMatch
        XCTAssertTrue(slide.waitForExistence(timeout: 5))
        slide.click()
        press(.rightArrow, in: app)
        XCTAssertTrue(app.webViews.staticTexts["Slide 2"].firstMatch.waitForExistence(timeout: 5))
        press(.leftArrow, in: app)
        XCTAssertTrue(slide.waitForExistence(timeout: 5))
        XCTAssertTrue(waitFor(title, valueContaining: "slides.html"))
        app.buttons["reader.previous"].firstMatch.click()
        XCTAssertTrue(waitFor(title, valueContaining: "login.html"))
        app.buttons["reader.back"].click()
        XCTAssertTrue(plan.waitForExistence(timeout: 5), "Back leads to the list")
    }

    @MainActor
    private func openOutput(_ path: String) -> XCUIApplication {
        let app = launch()
        openThread("th1", in: app)
        let tile = app.buttons["thread.output.\(path)"]
        XCTAssertTrue(tile.waitForExistence(timeout: 10))
        tile.click()
        XCTAssertTrue(shows((path as NSString).lastPathComponent, in: app))
        return app
    }

    /// A key that wrongly did something has had the time to.
    @MainActor
    private func press(_ key: XCUIKeyboardKey, in app: XCUIApplication) {
        app.typeKey(key, modifierFlags: [])
        RunLoop.current.run(until: Date().addingTimeInterval(0.3))
    }

    @MainActor
    private func shows(_ name: String, in app: XCUIApplication) -> Bool {
        let p = NSPredicate(format: "value == %@ OR label == %@", name, name)
        return XCTWaiter().wait(for: [expectation(for: p, evaluatedWith: app.staticTexts["output.title"])], timeout: 5) == .completed
    }
}
