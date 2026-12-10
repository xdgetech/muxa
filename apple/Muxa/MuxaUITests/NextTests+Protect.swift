import XCTest

/// Inbox categories and Protect (ADR 0118).
extension NextTests {
    @MainActor
    func testAProtectedItemOutlivesDeleteOlder() throws {
        let app = launch()
        let any = app.descendants(matching: .any)
        any["item.d3"].tap()
        let more = app.buttons["detail.more"]
        XCTAssertTrue(more.waitForExistence(timeout: 5))
        more.tap()
        let protect = app.buttons["detail.protect"]
        XCTAssertTrue(protect.waitForExistence(timeout: 5))
        protect.tap()
        XCTAssertTrue(any["detail.protected"].waitForExistence(timeout: 5))
        backToList(app)
        XCTAssertTrue(waitFor(any["item.d3"], labelContaining: "Protected"))

        app.buttons["inbox.filter"].tap()
        let deleteOlder = app.buttons["inbox.deleteOlder"]
        XCTAssertTrue(deleteOlder.waitForExistence(timeout: 5))
        deleteOlder.tap()
        let oneDay = app.buttons["inbox.deleteOlder.1"]
        XCTAssertTrue(oneDay.waitForExistence(timeout: 5))
        oneDay.tap()
        let confirm = app.buttons["inbox.deleteOlder.confirm"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        confirm.tap()
        XCTAssertTrue(waitForGone(any["item.d1"]))
        XCTAssertTrue(any["item.d3"].exists, "the protected item stays")
        XCTAssertTrue(any["item.d6"].exists, "the demo's protected item stays")
    }

    @MainActor
    func testRowsShowTheirCategory() throws {
        let app = launch()
        XCTAssertTrue(waitFor(app.descendants(matching: .any)["item.d4"], labelContaining: "Work"))
    }

    /// The bar shows the picked category; All brings back every item.
    @MainActor
    func testTheCategoryBarFiltersTheInbox() throws {
        let app = launch()
        let any = app.descendants(matching: .any)
        XCTAssertTrue(waitFor(any["item.d16"], labelContaining: "category Chief of Staff"))
        XCTAssertFalse(any["item.d17"].label.contains("category"), "a capture to read has no category")
        keep(app, "inbox-categories-default")
        let news = app.buttons["inbox.category.News"]
        XCTAssertTrue(news.waitForExistence(timeout: 5))
        news.tap()
        XCTAssertTrue(waitForGone(any["item.d1"]))
        XCTAssertTrue(any["item.d14"].exists && any["item.d15"].exists)
        XCTAssertFalse(any["item.d16"].exists)
        XCTAssertTrue(any["inbox.filter.strip"].exists, "the strip says how many show")
        XCTAssertTrue(app.staticTexts["Inbox · News"].exists)
        keep(app, "inbox-categories-news")
        app.buttons["inbox.category.all"].tap()
        XCTAssertTrue(any["item.d1"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Inbox"].exists)
    }

    /// A screenshot kept in the result bundle, to compare with the plan's mocks.
    func keep(_ app: XCUIApplication, _ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }
}
