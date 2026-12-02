import XCTest

/// Two demo hosts at once (`-demo2`, ADR 0109): "Demo" keeps bare ids, the
/// second host "Studio" gets `@1`.
extension NextTests {
    @MainActor
    func launchTwoHosts() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-demo2"]
        app.launch()
        XCTAssertTrue(app.descendants(matching: .any)["item.d1"].waitForExistence(timeout: 10))
        return app
    }

    @MainActor
    func testTwoHostsShareOneInboxWithTheirMarks() throws {
        let app = launchTwoHosts()
        let any = app.descendants(matching: .any)
        XCTAssertTrue(waitFor(any["item.d1"], labelContaining: "Demo"), "Demo's item keeps its id and gets its mark")
        // Neither host's items have a place on this device yet: Demo's come first.
        scrollInbox(to: any["item.d1@1"], in: app)
        XCTAssertTrue(waitFor(any["item.d1@1"], labelContaining: "Studio"), "Studio's item carries its mark")
    }

    /// Two ways to one host open at once: the second steps back, so each
    /// item and Task shows once.
    @MainActor
    func testOneHostReachedTwiceShowsOnce() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-demo-twice"]
        app.launch()
        let any = app.descendants(matching: .any)
        XCTAssertTrue(any["item.d1"].waitForExistence(timeout: 10))
        // Marks show only while two hosts are shown.
        XCTAssertFalse(waitFor(any["item.d1"], labelContaining: "Demo"), "the second way to Demo shows nothing")
    }

    @MainActor
    func testStartTaskFromAnItemPicksItsHost() throws {
        let app = launchTwoHosts()
        let item = app.descendants(matching: .any)["item.d2@1"]
        scrollInbox(to: item, in: app)
        item.tap()
        let make = app.buttons["detail.maketask"]
        let start = app.buttons["detail.starttask"]
        XCTAssertTrue(make.waitForExistence(timeout: 5) || start.exists)
        (make.exists ? make : start).tap()
        let host = app.descendants(matching: .any)["task.host"]
        XCTAssertTrue(host.waitForExistence(timeout: 10))
        XCTAssertTrue(waitFor(host, labelContaining: "Studio") || waitFor(host, valueContaining: "Studio"))
    }
}
