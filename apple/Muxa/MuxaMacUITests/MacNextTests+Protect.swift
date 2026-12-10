import XCTest

/// Inbox categories and Protect (ADR 0118).
extension MacNextTests {
    @MainActor
    func testAProtectedItemOutlivesDeleteOlder() throws {
        let app = launch()
        let any = app.descendants(matching: .any)
        any["item.d3"].click()
        let more = any["detail.more"]
        XCTAssertTrue(more.waitForExistence(timeout: 5))
        more.click()
        let protect = app.menuItems["Protect"]
        XCTAssertTrue(protect.waitForExistence(timeout: 5))
        protect.click()
        XCTAssertTrue(any["detail.protected"].waitForExistence(timeout: 5))

        any["inbox.more"].click()
        let submenu = app.menuItems["Delete Older Than"]
        XCTAssertTrue(submenu.waitForExistence(timeout: 5))
        submenu.hover()
        let oneDay = app.menuItems["1 day"]
        XCTAssertTrue(oneDay.waitForExistence(timeout: 5))
        oneDay.click()
        let delete = app.buttons["inbox.deleteOlder.confirm"]
        XCTAssertTrue(delete.waitForExistence(timeout: 5))
        let title = app.staticTexts["dialog.title"]
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        let says = (title.value as? String).flatMap { $0.isEmpty ? nil : $0 } ?? title.label
        XCTAssertTrue(says.contains("2 protected items stay"), "the count leaves out d3 and d6: \(says)")
        delete.click()
        XCTAssertTrue(waitForGone(any["item.d1"]))
        XCTAssertTrue(any["item.d3"].exists, "the protected item stays")
        XCTAssertTrue(any["item.d6"].exists, "the demo's protected item stays")
    }

    @MainActor
    func testACategoryChipFiltersTheInbox() throws {
        let app = launch()
        let any = app.descendants(matching: .any)
        let news = any["inbox.category.News"]
        XCTAssertTrue(news.waitForExistence(timeout: 5))
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "mac-inbox-categories-default"
        shot.lifetime = .keepAlways
        add(shot)
        news.click()
        XCTAssertTrue(waitForGone(any["item.d1"]))
        XCTAssertTrue(any["item.d14"].exists && any["item.d15"].exists)
        XCTAssertFalse(any["item.d16"].exists, "the Chief of Staff briefing is not News")
        XCTAssertTrue(app.staticTexts["Inbox · News"].exists)
        let picked = XCTAttachment(screenshot: app.screenshot())
        picked.name = "mac-inbox-categories-news"
        picked.lifetime = .keepAlways
        add(picked)
        any["inbox.category.all"].click()
        XCTAssertTrue(any["item.d1"].waitForExistence(timeout: 5))
    }
}
