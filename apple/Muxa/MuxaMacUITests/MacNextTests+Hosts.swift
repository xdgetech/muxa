import XCTest

/// Two demo hosts at once (`-demo2`, ADR 0109), as the iOS `NextTests`.
extension MacNextTests {
    @MainActor
    func testTwoHostsShareOneInboxWithTheirMarks() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-demo2"]
        app.launch()
        let any = app.descendants(matching: .any)
        XCTAssertTrue(any["item.d1@1"].waitForExistence(timeout: 10))
        XCTAssertTrue(any["item.d1"].exists, "Demo's item keeps its id")
        XCTAssertTrue(waitFor(any["item.d1@1"], labelContaining: "Studio"), "Studio's item carries its mark")
    }
}
