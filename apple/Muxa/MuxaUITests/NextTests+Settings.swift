import XCTest

/// Settings against the demo's in-memory settings, Start Task's line, and Remove anyway.
extension NextTests {
    @MainActor
    func testAWorkspaceIsAdded() throws {
        let app = launch()
        showSettings(app)
        let add = app.buttons["settings.addworkspace"]
        XCTAssertTrue(add.waitForExistence(timeout: 10))
        add.tap()
        type("Lab", into: app.textFields["workspace.name"])
        type("/demo/lab", into: app.textFields["workspace.root"])
        app.buttons["editor.save"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["settings.workspace.Lab"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testTheThemeIsPickedOnThisDeviceAndKept() throws {
        var app = launch()
        openAppearance(app)
        let dracula = app.buttons["terminal.theme.dracula"]
        XCTAssertTrue(dracula.waitForExistence(timeout: 5))
        XCTAssertTrue(app.descendants(matching: .any)["terminal.preview"].exists)
        dracula.tap()
        XCTAssertTrue(dracula.isSelected, "the picked theme is marked")

        // The pick stays on the device (ADR 0091).
        app.terminate()
        app = launch()
        openAppearance(app)
        XCTAssertTrue(app.buttons["terminal.theme.dracula"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["terminal.theme.dracula"].isSelected, "the pick survives a relaunch")

        // Back to the default, so the other tests see the usual colors.
        app.buttons["terminal.theme.muxa-dark"].tap()
        XCTAssertTrue(app.buttons["terminal.theme.muxa-dark"].isSelected)
    }

    @MainActor
    func testAutomaticAndAnEditedThemeArePicked() throws {
        let app = launch()
        openAppearance(app)
        let automatic = app.buttons["terminal.theme.automatic"]
        XCTAssertTrue(automatic.waitForExistence(timeout: 5))
        automatic.tap()
        XCTAssertTrue(automatic.isSelected, "Automatic is the pick")
        XCTAssertFalse(app.buttons["terminal.theme.muxa-dark"].isSelected, "no single theme is marked under Automatic")

        // An edit to Dracula goes into its own theme, which becomes the pick (ADR 0091 amendment 1).
        app.buttons["terminal.theme.dracula"].tap()
        app.buttons["appearance.edit"].tap()
        let accent = app.textFields["edit.token.accent"]
        XCTAssertTrue(accent.waitForExistence(timeout: 5))
        accent.tap()
        accent.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 12) + "#ff79c6")
        app.buttons["edit.save"].tap()
        let custom = app.buttons["terminal.theme.dracula-custom"]
        XCTAssertTrue(custom.waitForExistence(timeout: 5))
        XCTAssertTrue(custom.isSelected, "the edited theme is the pick")

        // Leave the device as the other tests expect it.
        app.buttons["terminal.remove.dracula-custom"].tap()
        XCTAssertFalse(custom.waitForExistence(timeout: 2))
        app.buttons["terminal.theme.muxa-dark"].tap()
        XCTAssertTrue(app.buttons["terminal.theme.muxa-dark"].isSelected)
    }

    /// Settings › Appearance. The row is last, and a list loads its rows only once they scroll in.
    @MainActor
    private func openAppearance(_ app: XCUIApplication) {
        showSettings(app)
        let list = app.descendants(matching: .any)["settings.list"].firstMatch
        XCTAssertTrue(list.waitForExistence(timeout: 10))
        let row = app.buttons["settings.terminal"]
        for _ in 0..<5 where !(row.exists && row.isHittable) { list.swipeUp() }
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        row.tap()
    }

    @MainActor
    func testAConnectionWithASecretShowsSet() throws {
        let app = launch()
        openWorkspace(app, tab: "ws.tab.connections")
        XCTAssertTrue(app.descendants(matching: .any)["ws.note"].waitForExistence(timeout: 5))
        app.buttons["connection.add"].tap()
        type("notion", into: app.textFields["connection.name"])
        type("NOTION_TOKEN", into: app.textFields["connection.env"])
        type("not-a-real-token", into: app.secureTextFields["connection.secret"])
        app.buttons["editor.save"].tap()
        let row = app.descendants(matching: .any)["connection.notion"]
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        XCTAssertTrue(waitFor(row, labelContaining: "set"))
        XCTAssertFalse(row.label.contains("not-a-real-token"))
    }

    @MainActor
    func testAnMcpServerIsAdded() throws {
        let app = launch()
        openWorkspace(app, tab: "ws.tab.mcp")
        app.buttons["mcp.add"].tap()
        type("search", into: app.textFields["mcp.name"])
        type("npx", into: app.textFields["mcp.command"])
        type("search-mcp", into: app.textFields["mcp.args"])
        app.buttons["editor.save"].tap()
        let row = app.descendants(matching: .any)["mcp.search"]
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        XCTAssertTrue(row.label.contains("npx search-mcp"))
    }

    /// ADR 0126: one tap makes a repo a Project, and its description is edited.
    @MainActor
    func testARepoStartsAProject() throws {
        let app = launch()
        openWorkspace(app, tab: "ws.tab.general")
        let start = app.buttons["project.from.app"]
        scrollTo(start, in: app)
        start.tap()
        let row = app.descendants(matching: .any)["project.app"]
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        XCTAssertTrue(start.waitForNonExistence(timeout: 5))
        row.tap()
        type("The web shop", into: app.descendants(matching: .any)["project.description"])
        app.buttons["editor.save"].tap()
        XCTAssertTrue(waitFor(row, labelContaining: "The web shop"))
    }

    /// ADR 0117: the row's switch turns a server off, and editing it keeps it off.
    @MainActor
    func testAnMcpServerIsTurnedOffAndStaysOffWhenEdited() throws {
        let app = launch()
        openWorkspace(app, tab: "ws.tab.mcp")
        let toggle = app.switches["mcp.docs.enabled"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        XCTAssertTrue(waitFor(toggle, valueContaining: "1"))
        toggle.tap()
        XCTAssertTrue(waitFor(toggle, valueContaining: "0"))
        let row = app.descendants(matching: .any)["mcp.docs"]
        XCTAssertTrue(waitFor(row, labelContaining: "off"))
        row.tap()
        app.buttons["editor.save"].tap()
        XCTAssertTrue(waitFor(toggle, valueContaining: "0"))
        XCTAssertTrue(waitFor(row, labelContaining: "off"))
    }

    @MainActor
    func testARoutinesInstructionsAreEdited() throws {
        let app = launch()
        openWorkspace(app, tab: "ws.tab.routines")
        let row = app.descendants(matching: .any)["settings.routine.dependency-digest"]
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        row.tap()
        let editor = app.textViews["routine.instructions"]
        scrollTo(editor, in: app)
        editor.tap()
        editor.typeText(" Skip dev dependencies.")
        app.buttons["editor.save"].tap()
        XCTAssertTrue(waitForGone(editor))
        row.tap()
        scrollTo(editor, in: app)
        XCTAssertTrue(waitFor(editor, valueContaining: "Skip dev dependencies."))
    }

    @MainActor
    func testStartTaskShowsWhatTheWorkspacesAgentsGet() throws {
        let app = launch()
        openNewTask(app)
        XCTAssertTrue(app.textFields["task.title"].waitForExistence(timeout: 10))
        let line = app.staticTexts["task.tools"]
        scrollTo(line, in: app)
        XCTAssertEqual(line.label, "This Workspace's agents get: github, linear · MCP: docs")
        XCTAssertFalse(app.switches["task.connection.github"].exists)
    }

    @MainActor
    func testRemoveAnywayClosesATaskWhoseWorktreeHoldsWork() throws {
        let app = launch()
        let item = app.descendants(matching: .any)["item.d8"]
        scrollTo(item, in: app)
        item.tap()
        XCTAssertTrue(app.staticTexts["detail.title"].waitForExistence(timeout: 5))
        app.buttons["detail.main"].tap()
        // The alert's button and its action share the name.
        let force = app.alerts.buttons["Remove Anyway"].firstMatch
        XCTAssertTrue(force.waitForExistence(timeout: 5))
        force.tap()
        XCTAssertTrue(waitForGone(force))
        backToList(app)
        XCTAssertTrue(waitForGone(app.descendants(matching: .any)["item.d8"]))
    }

    @MainActor
    func testABotsDecideItemShowsItsLinkAndProposal() throws {
        let app = launch()
        let item = app.descendants(matching: .any)["item.d10"]
        scrollTo(item, in: app)
        XCTAssertTrue(item.label.contains("pr-watch"), item.label)
        item.tap()
        XCTAssertTrue(app.staticTexts["detail.title"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.descendants(matching: .any)["item.bot"].exists)
        let link = app.buttons["detail.link.0"]
        scrollTo(link, in: app)
        XCTAssertTrue(link.label.contains("PR #57"))
        let proposal = app.staticTexts["detail.proposal"]
        scrollTo(proposal, in: app)
        XCTAssertEqual(proposal.label, "Looks good to me. Merging with squash.")
    }

    @MainActor
    func testABotIsAddedWithItsSoul() throws {
        let app = launch()
        openWorkspace(app, tab: "ws.tab.bots")
        XCTAssertTrue(app.descendants(matching: .any)["settings.bot.pr-watch"].waitForExistence(timeout: 5))
        app.buttons["bot.add"].tap()
        type("triage", into: app.textFields["bot.name"])
        let soul = app.textViews["bot.soul"]
        scrollTo(soul, in: app)
        soul.tap()
        soul.typeText("I sort what came in overnight.")
        app.buttons["editor.save"].tap()
        let row = app.descendants(matching: .any)["settings.bot.triage"]
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        row.tap()
        scrollTo(soul, in: app)
        XCTAssertTrue(waitFor(soul, valueContaining: "I sort what came in overnight."))
    }

    @MainActor
    func testARoutineJoinsABotAndRunsReadOnly() throws {
        let app = launch()
        openWorkspace(app, tab: "ws.tab.routines")
        let row = app.descendants(matching: .any)["settings.routine.dependency-digest"]
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        row.tap()
        let bot = app.buttons["routine.bot"]
        scrollTo(bot, in: app)
        bot.tap()
        app.buttons["pr-watch"].firstMatch.tap()
        let readOnly = app.switches["routine.readonly"]
        scrollTo(readOnly, in: app)
        readOnly.switches.firstMatch.tap()
        app.buttons["editor.save"].tap()
        XCTAssertTrue(waitFor(row, labelContaining: "pr-watch"))
    }

    /// Settings: the phone's tab, or the gear at the foot of the tablet's sidebar.
    func showSettings(_ app: XCUIApplication) {
        show(app, tab: "Settings", segment: "home.settings")
    }

    /// A demo Workspace, `app` unless named, on one of its tabs.
    func openWorkspace(_ app: XCUIApplication, tab: String, name: String = "app") {
        showSettings(app)
        let row = app.descendants(matching: .any)["settings.workspace.\(name)"]
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.tap()
        let button = app.buttons[tab]
        XCTAssertTrue(button.waitForExistence(timeout: 5))
        button.tap()
    }

    func type(_ text: String, into field: XCUIElement) {
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText(text)
    }

    /// A Form or List loads its rows lazily: swipe until the element is there.
    func scrollTo(_ e: XCUIElement, in app: XCUIApplication) {
        for _ in 0..<6 where !(e.exists && e.isHittable) {
            app.swipeUp()
        }
        XCTAssertTrue(e.waitForExistence(timeout: 5))
    }

    /// Swipes the Inbox list itself: on a tablet the middle of the app is the detail pane.
    func scrollInbox(to e: XCUIElement, in app: XCUIApplication) {
        let list = app.descendants(matching: .any)["inbox.list"]
        XCTAssertTrue(list.waitForExistence(timeout: 5))
        for _ in 0..<12 where !(e.exists && e.isHittable) {
            // Slow: a fling can carry the row past the screen, and the list drops it.
            list.swipeUp(velocity: .slow)
        }
        XCTAssertTrue(e.waitForExistence(timeout: 5))
    }
}
