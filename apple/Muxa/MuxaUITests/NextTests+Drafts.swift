import XCTest

/// Unsent text stays with whom it is for (ADR 0146), against the demo.
extension NextTests {
    @MainActor
    func testUnsentTextStaysWithItsProjectAndThread() throws {
        let app = launch()
        showWork(app)
        openProject(app)
        let field = app.descendants(matching: .any)["project.field"].firstMatch
        enter("Half a sentence", into: field)
        app.descendants(matching: .any)["project.chat"].firstMatch.tap()
        XCTAssertTrue(waitForGone(field))
        app.descendants(matching: .any)["project.threads"].firstMatch.tap()
        XCTAssertTrue(waitFor(field, valueContaining: "Half a sentence"))

        backToWork(app)
        openProject(app, "Launch")
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        XCTAssertFalse((field.value as? String ?? "").contains("Half"), "another Project's field is empty")

        backToWork(app)
        openThread("th1", in: app)
        let thread = app.descendants(matching: .any)["thread.field"].firstMatch
        enter("About the first", into: thread)
        backToProject(app)
        XCTAssertTrue(waitFor(field, valueContaining: "Half a sentence"))
        app.buttons["project.thread.th3"].tap()
        XCTAssertTrue(thread.waitForExistence(timeout: 5))
        XCTAssertFalse((thread.value as? String ?? "").contains("About"), "another Thread's field is empty")
        backToProject(app)
        app.buttons["project.thread.th1"].tap()
        XCTAssertTrue(waitFor(thread, valueContaining: "About the first"))
    }

    private func enter(_ text: String, into field: XCUIElement) {
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap()
        field.typeText(text)
    }

    /// A tablet shows the list beside the page.
    private func backToWork(_ app: XCUIApplication) {
        if !app.buttons["work.project.Launch"].isHittable { app.navigationBars.buttons.firstMatch.tap() }
        XCTAssertTrue(app.buttons["work.project.Launch"].waitForExistence(timeout: 5))
    }
}
