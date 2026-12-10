import XCTest

/// Inbox categories and Protect (ADR 0116).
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
}
