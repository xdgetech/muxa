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
        // Either way can connect first; the item's id says which one did.
        let item = any.matching(NSPredicate(format: "identifier == 'item.d1' OR identifier BEGINSWITH 'item.d1@'"))
        XCTAssertTrue(item.firstMatch.waitForExistence(timeout: 10))
        // Marks show only while two hosts are shown.
        XCTAssertFalse(waitFor(item.firstMatch, labelContaining: "Demo"), "the second way to Demo shows nothing")
        XCTAssertEqual(Set(item.allElementsBoundByIndex.map(\.identifier)).count, 1, "each item shows once")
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

    /// Bots lists every host's Bots by (Workspace, host), with no Host picker
    /// (ADR 0109, addendum 2): two hosts' pr-watch are two rows.
    @MainActor
    func testBotsListEveryHostsBots() throws {
        let app = launchTwoHosts()
        showBots(app)
        let any = app.descendants(matching: .any)
        XCTAssertTrue(app.buttons["bot.app.pr-watch"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["bot.app.pr-watch@1"].waitForExistence(timeout: 10), "Studio's pr-watch is its own row")
        XCTAssertTrue(waitFor(any["bots.workspace.app@1"], labelContaining: "Studio"), "its group carries the mark")
        XCTAssertFalse(any["scope.host"].exists, "Bots has no Host picker")
        let copy = app.buttons["bot.site.copy-review@1"]
        scrollBots(to: copy, in: app)
        XCTAssertTrue(copy.exists)
        let loose = any["routine.link-check@1"]
        scrollBots(to: loose, in: app)
        XCTAssertTrue(loose.exists, "Studio's Routine without a Bot is in the one section")
    }

    /// Studio's pr-watch opens on its own page: Studio's settings, its mark.
    @MainActor
    func testABotOfTheSecondHostOpensOnItsHost() throws {
        let app = launchTwoHosts()
        showBots(app)
        let bot = app.buttons["bot.app.pr-watch@1"]
        XCTAssertTrue(bot.waitForExistence(timeout: 10))
        bot.tap()
        XCTAssertTrue(app.staticTexts["bot.title"].waitForExistence(timeout: 10))
        let description = app.staticTexts["Watches the studio's release PRs"]
        XCTAssertTrue(description.waitForExistence(timeout: 5), "the page reads Studio's settings")
        app.buttons["bot.tab.routines"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["bot.routine.nightly-build"].waitForExistence(timeout: 5),
                      "and Studio's Routines")
    }

    @MainActor
    func testNewBotHasAHostRow() throws {
        let app = launchTwoHosts()
        showBots(app)
        let new = app.buttons["bots.new"]
        XCTAssertTrue(new.waitForExistence(timeout: 10))
        XCTAssertTrue(waitFor(new, enabled: true))
        new.tap()
        XCTAssertTrue(app.descendants(matching: .any)["newbot.host"].waitForExistence(timeout: 5))
    }

    func scrollBots(to e: XCUIElement, in app: XCUIApplication) {
        let list = app.descendants(matching: .any)["bots.list"]
        XCTAssertTrue(list.waitForExistence(timeout: 5))
        for _ in 0..<6 where !(e.exists && e.isHittable) {
            list.swipeUp()
        }
        XCTAssertTrue(e.waitForExistence(timeout: 5))
    }
}
