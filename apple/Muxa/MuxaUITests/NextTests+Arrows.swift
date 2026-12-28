import XCTest

/// A hardware keyboard's `←` and `→` show the previous and next file.
extension NextTests {
    @MainActor
    func testTheArrowKeysMoveThroughTheOutputs() throws {
        let app = openOutput("PLAN.md")
        app.typeKey(.leftArrow, modifierFlags: [])
        // No tap first; each key moves once, and the ends hold.
        for name in ["login.png", "login.html", "test-results.txt", "test-results.txt"] {
            app.typeKey(.rightArrow, modifierFlags: [])
            XCTAssertTrue(shows(name, in: app), name)
            attachArrows(app, name)
        }
        for name in ["login.html", "login.png", "PLAN.md"] {
            app.typeKey(.leftArrow, modifierFlags: [])
            XCTAssertTrue(shows(name, in: app), name)
        }
    }

    /// A tap gives the page the keyboard; its input keeps the arrows, the rest of it does not.
    @MainActor
    func testTheArrowKeysMoveAfterATapInThePage() throws {
        let app = openOutput("PLAN.md")
        app.webViews.firstMatch.tap()
        app.typeKey(.rightArrow, modifierFlags: [])
        XCTAssertTrue(shows("login.png", in: app))
        app.typeKey(.rightArrow, modifierFlags: [])
        XCTAssertTrue(shows("login.html", in: app))
        let input = app.webViews.textFields.firstMatch
        XCTAssertTrue(input.waitForExistence(timeout: 10))
        input.tap()
        app.typeKey(.leftArrow, modifierFlags: [])
        app.typeKey(.rightArrow, modifierFlags: [])
        XCTAssertTrue(shows("login.html", in: app))
        app.webViews.staticTexts["Stay signed in"].firstMatch.tap()
        app.typeKey(.rightArrow, modifierFlags: [])
        XCTAssertTrue(shows("test-results.txt", in: app))
    }

    @MainActor
    func testTheArrowKeysStayInTheFieldUnderAnOutput() throws {
        let app = openOutput("screenshots/login.png")
        let field = app.descendants(matching: .any).matching(identifier: "thread.field").allElementsBoundByIndex.last { $0.isHittable }
        let under = try XCTUnwrap(field)
        under.tap()
        app.typeText("ac")
        app.typeKey(.leftArrow, modifierFlags: [])
        app.typeText("b")
        XCTAssertTrue(waitFor(under, valueContaining: "abc"))
        app.typeKey(.rightArrow, modifierFlags: [])
        app.typeKey(.rightArrow, modifierFlags: [])
        XCTAssertTrue(shows("login.png", in: app))
        attachArrows(app, "field")
    }

    /// Documents step in the list's order; a page with its own arrow keys keeps them once tapped.
    @MainActor
    func testTheArrowKeysMoveThroughTheReadersDocuments() throws {
        let app = launch()
        app.buttons["needsyou.t2"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["focus.pane"].waitForExistence(timeout: 10))
        app.buttons["focus.reader"].tap()
        let plan = app.descendants(matching: .any)["reader.file.PLAN.md"]
        XCTAssertTrue(plan.waitForExistence(timeout: 10))
        plan.tap()
        let title = app.staticTexts["reader.title"]
        for name in ["TASK.md", "report.md", "login.html", "slides.html"] {
            app.typeKey(.rightArrow, modifierFlags: [])
            XCTAssertTrue(waitFor(title, labelContaining: name), name)
        }
        let slide = app.webViews.staticTexts["Slide 1"].firstMatch
        XCTAssertTrue(slide.waitForExistence(timeout: 10))
        slide.tap()
        app.typeKey(.rightArrow, modifierFlags: [])
        XCTAssertTrue(app.webViews.staticTexts["Slide 2"].firstMatch.waitForExistence(timeout: 5))
        app.typeKey(.leftArrow, modifierFlags: [])
        XCTAssertTrue(slide.waitForExistence(timeout: 5))
        XCTAssertTrue(waitFor(title, labelContaining: "slides.html"))
        attachArrows(app, "slides")
        app.buttons["reader.previous"].tap()
        XCTAssertTrue(waitFor(title, labelContaining: "login.html"))
    }

    @MainActor
    private func openOutput(_ path: String) -> XCUIApplication {
        let app = launch()
        showWork(app)
        openThread("th1", in: app)
        let tile = app.buttons["thread.output.\(path)"]
        XCTAssertTrue(tile.waitForExistence(timeout: 10))
        scrollTo(tile, in: app)
        tile.tap()
        XCTAssertTrue(shows((path as NSString).lastPathComponent, in: app))
        return app
    }

    /// The name stays: a key that counted twice has had the time to.
    @MainActor
    private func shows(_ name: String, in app: XCUIApplication) -> Bool {
        let title = app.staticTexts["output.title"]
        guard waitFor(title, labelContaining: name) else { return false }
        RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        return title.label == name
    }

    @MainActor
    private func attachArrows(_ app: XCUIApplication, _ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "arrows-\(name)"
        shot.lifetime = .keepAlways
        add(shot)
    }
}
