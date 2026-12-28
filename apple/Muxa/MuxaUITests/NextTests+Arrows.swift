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
        // On iOS a tap on plain text leaves the cursor in the input; one on a button does not.
        app.webViews.buttons["Continue"].firstMatch.tap()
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

    /// Documents step in the list's order. iOS gives a page no keys outside an input, so
    /// slides do not take the arrows there, as they do on the Mac.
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
        app.buttons["reader.next"].tap()
        XCTAssertTrue(waitFor(title, labelContaining: "TASK.md"))
        app.buttons["reader.previous"].tap()
        XCTAssertTrue(waitFor(title, labelContaining: "PLAN.md"))
        for name in ["TASK.md", "report.md", "login.html", "slides.html"] {
            app.typeKey(.rightArrow, modifierFlags: [])
            XCTAssertTrue(waitFor(title, labelContaining: name), name)
        }
        let slide = app.webViews.staticTexts["Slide 1"].firstMatch
        XCTAssertTrue(slide.waitForExistence(timeout: 10))
        slide.tap()
        attachArrows(app, "slides")
        app.typeKey(.leftArrow, modifierFlags: [])
        XCTAssertTrue(waitFor(title, labelContaining: "login.html"))
        app.buttons["reader.previous"].tap()
        XCTAssertTrue(waitFor(title, labelContaining: "report.md"))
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
