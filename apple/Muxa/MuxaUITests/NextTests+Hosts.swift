import XCTest

/// Two demo hosts at once (`-demo2`, ADR 0109): "Demo" keeps bare ids, the
/// second host "Studio" gets `@1`.
extension NextTests {
    @MainActor
    func launchTwoHosts() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-demo2"]
        app.launch()
        XCTAssertTrue(app.descendants(matching: .any)["item.d1@1"].waitForExistence(timeout: 10))
        return app
    }

    @MainActor
    func testTwoHostsShareOneInboxWithTheirMarks() throws {
        let app = launchTwoHosts()
        let any = app.descendants(matching: .any)
        XCTAssertTrue(any["item.d1"].exists, "Demo's item keeps its id")
        XCTAssertTrue(waitFor(any["item.d1@1"], labelContaining: "Studio"), "Studio's item carries its mark")
        XCTAssertTrue(waitFor(any["item.d1"], labelContaining: "Demo"))
    }

    @MainActor
    func testStartTaskFromAnItemPicksItsHost() throws {
        let app = launchTwoHosts()
        app.descendants(matching: .any)["item.d2@1"].tap()
        let make = app.buttons["detail.maketask"]
        let start = app.buttons["detail.starttask"]
        XCTAssertTrue(make.waitForExistence(timeout: 5) || start.exists)
        (make.exists ? make : start).tap()
        let host = app.descendants(matching: .any)["task.host"]
        XCTAssertTrue(host.waitForExistence(timeout: 10))
        XCTAssertTrue(waitFor(host, labelContaining: "Studio") || waitFor(host, valueContaining: "Studio"))
    }
}
