import Foundation
import Testing

@testable import MuxaV2

/// The client against the in-memory demo server.
struct DemoTests {
    func open() async throws -> V2Client {
        try await V2Client.open(DemoChannel(), name: "test")
    }

    /// Two demo hosts say who they are, and their ids collide on purpose (ADR 0109).
    @Test(.timeLimit(.minutes(1)))
    func eachDemoHostNamesItself() async throws {
        let a = try await open()
        let b = try await V2Client.open(DemoChannel(content: .second), name: "test")
        #expect(await a.host?.name == "Demo")
        #expect(await b.host?.name == "Studio")
        #expect(await a.host?.id != b.host?.id)
        let shared = Set(try await a.terminals().map(\.id)).intersection(try await b.terminals().map(\.id))
        #expect(shared.contains("t1"))
    }

    /// Studio has its own Bots, one named as the standard demo's, and its own counts (ADR 0109, addendum 2).
    @Test(.timeLimit(.minutes(1)))
    func theSecondDemoHostHasItsOwnBots() async throws {
        let b = try await V2Client.open(DemoChannel(content: .second), name: "test")
        let bots = try await b.settings().workspaces.flatMap { w in w.bots.map { "\(w.name)/\($0.name)" } }
        #expect(bots == ["app/pr-watch", "site/copy-review"])
        let routines = try await b.routines().routines
        #expect(routines.first { $0.bot == nil }?.name == "link-check")
        #expect(routines.first { $0.bot == "pr-watch" }?.name == "nightly-build")
    }

    @Test(.timeLimit(.minutes(1)))
    func theDemoHostIsReadyButForCodex() async throws {
        let c = try await open()
        #expect(await c.backend == "demo")
        let check = try await c.hostCheck()
        #expect(check.open.map(\.id) == ["codex"])
        #expect(check.open.first?.fix?.command == "npm install -g @openai/codex")
    }

    /// Get started on a new host (ADR 0111): a Workspace added in Settings is one
    /// Start Task can pick, and a login terminal marks its agent logged in.
    @Test(.timeLimit(.minutes(1)))
    func anEmptyHostGetsAWorkspaceAndAnAgentLogin() async throws {
        let c = try await V2Client.open(DemoChannel(content: .emptyHost), name: "test")
        #expect(try await c.workspaces().isEmpty)
        let check = try await c.hostCheck()
        #expect(check.setup.isEmpty)
        #expect(check.agents.map(\.state) == [.loggedOut, .missing])
        #expect(check.suggestedRoots.first?.path == "~/Projects")

        var settings = try await c.settings()
        settings = try await c.settingsUpdate(revision: settings.revision, ops: [
            .workspaceAdd(name: "Projects", root: "~/Projects"),
            .workspaceUpdate(workspace: "Projects", agentCommand: .set("codex")),
            .subscriptionAdd(subscription: SubscriptionSpec(name: "claude", agent: "claude-code", home: "~/.claude")),
        ])
        #expect(try await c.workspaces().map(\.agent) == ["codex"])
        _ = try await c.loginStart("claude")
        #expect(try await c.hostCheck().agents.map(\.state) == [.ready, .missing])
    }

    @Test
    func anAgentKindComesFromTheCommandsProgram() {
        #expect(AgentKind.of(command: "claude --verbose") == .claude)
        #expect(AgentKind.of(command: "/opt/homebrew/bin/codex") == .codex)
        #expect(AgentKind.of(command: "aider") == nil)
        #expect(AgentKind.of(command: nil) == nil)
    }

    @Test(.timeLimit(.minutes(1)))
    func aTerminalShowsItsScreenAndEchoes() async throws {
        let c = try await open()
        let shell = try #require(try await c.terminals().first { $0.name == "shell" })
        var events = c.events.makeAsyncIterator()
        let ch = try await c.attach(shell.id, cols: 80, rows: 24)
        #expect(await events.next() == .paint(channel: ch))
        #expect(await events.next() == .output(channel: ch, bytes: Array("$ ".utf8)))
        try await c.input(ch, Array("ls\r".utf8))
        #expect(await events.next() == .output(channel: ch, bytes: Array("ls\r\n".utf8)))
    }

    /// fix-login runs Codex, which takes the mouse: a click reaches the program and is not echoed.
    @Test(.timeLimit(.minutes(1)))
    func aMouseReportIsNotEchoed() async throws {
        let c = try await open()
        var events = c.events.makeAsyncIterator()
        let ch = try await c.attach("t1", cols: 80, rows: 24)
        #expect(await events.next() == .paint(channel: ch))
        guard case .output(_, let screen)? = await events.next() else { return #expect(Bool(false)) }
        #expect(String(decoding: screen, as: UTF8.self).contains("\u{1b}[?1003h"))
        try await c.input(ch, Array("\u{1b}[<0;5;3M\u{1b}[<0;5;3m".utf8))
        try await c.input(ch, Array("y".utf8))
        #expect(await events.next() == .output(channel: ch, bytes: Array("y".utf8)))
    }

    /// Codex keeps its own history: a wheel-up press draws older lines, a wheel-down the screen again.
    @Test(.timeLimit(.minutes(1)))
    func aWheelPressScrollsAProgramThatTakesTheMouse() async throws {
        let c = try await open()
        var events = c.events.makeAsyncIterator()
        let ch = try await c.attach("t1", cols: 80, rows: 24)
        #expect(await events.next() == .paint(channel: ch))
        _ = await events.next()
        try await c.input(ch, Array("\u{1b}[<64;5;3M".utf8))
        guard case .output(_, let up)? = await events.next() else { return #expect(Bool(false)) }
        #expect(String(decoding: up, as: UTF8.self).contains("Planning the session refresh"))
        try await c.input(ch, Array("\u{1b}[<65;5;3M".utf8))
        guard case .output(_, let down)? = await events.next() else { return #expect(Bool(false)) }
        #expect(!String(decoding: down, as: UTF8.self).contains("Planning the session refresh"))
    }

    /// Codex's copy key (Ctrl+O) sends its last message as OSC 52, as Codex does under muxa.
    @Test(.timeLimit(.minutes(1)))
    func codexsCopyKeySendsAClipboardWrite() async throws {
        let c = try await open()
        var events = c.events.makeAsyncIterator()
        let ch = try await c.attach("t1", cols: 80, rows: 24)
        #expect(await events.next() == .paint(channel: ch))
        _ = await events.next()
        try await c.input(ch, [0x0f])
        let b64 = Data(DemoServer.codexCopied.utf8).base64EncodedString()
        #expect(await events.next() == .output(channel: ch, bytes: Array("\u{1b}]52;c;\(b64)\u{07}".utf8)))
        #expect(DemoServer.codexCopied.contains("\n") && DemoServer.codexCopied.contains("更新"))
    }

    @Test(.timeLimit(.minutes(1)))
    func aCaptureGoesOnTopAndWatchersSeeIt() async throws {
        let c = try await open()
        try await c.watch()
        var events = c.events.makeAsyncIterator()
        let capture = try await c.parseCapture("reply Sam #personal due tomorrow", today: "2026-11-25")
        #expect(capture == Capture(kind: .reply, title: "Sam", workspace: "Personal", due: "2026-11-26"))
        let inbox = try await c.inbox(.inboxAdd(capture))
        #expect(inbox.items.first?.title == "Sam")
        #expect(await events.next() == .inbox(inbox))
        let done = try await c.inbox(.inboxDone(item: inbox.items[0].id))
        #expect(done.done.first?.title == "Sam")
    }

    @Test(.timeLimit(.minutes(1)))
    func deleteOlderKeepsOnlyNewerItems() async throws {
        let c = try await open()
        // The demo's own items are from 2025; a capture made now is not a day old.
        _ = try await c.inbox(.inboxAdd(Capture(kind: .todo, title: "fresh")))
        let inbox = try await c.inbox(.inboxDeleteOlder(days: 1))
        // The demo's protected item stays (ADR 0118).
        #expect(inbox.items.map(\.title) == ["fresh", "Renew the domain"])
        #expect(inbox.done.isEmpty)
        await #expect(throws: (any Error).self) { try await c.inbox(.inboxDeleteOlder(days: 0)) }
    }

    @Test(.timeLimit(.minutes(1)))
    func laterMovesAnItemToTheBottom() async throws {
        let c = try await open()
        let before = try await c.inbox().items.map(\.id)
        let after = try await c.inbox(.inboxLater(item: before[0])).items.map(\.id)
        #expect(after == Array(before.dropFirst()) + [before[0]])
    }

    @Test(.timeLimit(.minutes(1)))
    func turnedOffRoutinesAreReportedUntilTurnedOn() async throws {
        let c = try await open()
        #expect(try await c.routines().off == [RoutinesOff(workspace: "Personal", count: 1)])
        let settings = try await c.settings()
        _ = try await c.settingsUpdate(revision: settings.revision,
                                       ops: [.routinesGate(workspace: "Personal", enabled: true)])
        #expect(try await c.routines().off.isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func aBotsItemsCarryTheirLinksAndProposal() async throws {
        let c = try await open()
        let items = try await c.inbox().items.filter { $0.bot == "pr-watch" }
        // d12 is pr-watch's settings proposal from a talk (ADR 0083).
        #expect(items.map(\.id) == ["d10", "d11", "d12"])
        #expect(items[0].proposal?.target == "example/app#57")
        #expect(items[1].links?.first?.url.hasPrefix("https://") == true)
        let scan = try #require(try await c.routines().routines.first { $0.name == "scan" })
        #expect(scan.bot == "pr-watch")
    }

    @Test(.timeLimit(.minutes(1)))
    func aRunningRoutineIsAConflict() async throws {
        let c = try await open()
        let routines = try await c.routines().routines
        #expect(routines.map(\.name) == ["dependency-digest", "nightly-backup", "release-notes", "scan"])
        try await c.runRoutine(workspace: "app", name: "release-notes")
        await #expect(throws: V2Error.refused(code: "conflict", message: "release-notes already runs")) {
            try await c.runRoutine(workspace: "app", name: "release-notes")
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func aTaskStartsInItsPlaceOnce() async throws {
        let c = try await open()
        let (audit, existing) = try await c.startTask(workspace: "app", title: "Audit", places: [.read(repo: "/demo/app")])
        #expect(audit.name == "Audit" && !existing && audit.branch == nil)
        let (fix, _) = try await c.startTask(
            workspace: "app", title: "Fix", places: [.branch(repo: "/demo/app", branch: "fix-2")])
        #expect(fix.branch == "fix-2")
        let (again, running) = try await c.startTask(
            workspace: "app", title: "Fix", places: [.branch(repo: "/demo/app", branch: "fix-2")])
        #expect(running && again.id == fix.id)
    }

    @Test(.timeLimit(.minutes(1)))
    func aBranchAnotherWorkspacesTaskUsesIsRefused() async throws {
        let c = try await open()
        let fix = [PlaceSpec.branch(repo: "/demo/app", branch: "fix-2")]
        _ = try await c.startTask(workspace: "app", title: "Fix", places: fix)
        await #expect(throws: V2Error.refused(
            code: "conflict",
            message: "The branch fix-2 is in use by a Task in the Workspace app. Pick another branch, or open that Task."))
        {
            try await c.startTask(workspace: "Personal", title: "Fix", places: fix)
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func aMigratedTaskResumesInItsPlace() async throws {
        let c = try await open()
        let item = try #require(try await c.inbox().items.first { $0.place != nil })
        let place = try #require(item.place)
        let (t, existing) = try await c.startTask(
            workspace: place.workspace, title: "Tidy the release notes", places: [.existing(path: place.path)])
        #expect(t.name == "Tidy the release notes" && !existing && t.taskDir == place.path)
        let (again, running) = try await c.startTask(
            workspace: place.workspace, title: "Tidy the release notes", places: [.existing(path: place.path)])
        #expect(running && again.id == t.id)
        await #expect(throws: V2Error.self) {
            try await c.startTask(workspace: "app", title: "X", places: [.existing(path: place.path), .folder])
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func aCheckoutRunsOneAgentInTheReposOwnFolder() async throws {
        let c = try await open()
        let (t, existing) = try await c.startTask(workspace: "app", title: "app main", places: [.checkout(repo: "app")])
        #expect(!existing && t.taskDir == "/demo/app" && t.labels["muxa.checkout"] == "app")
        let (again, running) = try await c.startTask(workspace: "app", title: "app main", places: [.checkout(repo: "app")])
        #expect(running && again.id == t.id)
    }

    @Test(.timeLimit(.minutes(1)))
    func aTaskStartsWithItsLoopAndGetsANewID() async throws {
        let c = try await open()
        let review = try #require(try await c.inbox().items.first { $0.kind == .review })
        _ = try await c.inbox(.inboxApprove(item: review.id))
        let (t, _) = try await c.startTask(
            workspace: "app", title: "Tests", loop: LoopSpec(check: "make lint", maxAttempts: 2))
        // Approve closed one of three terminals: the new one must not take the shell's id.
        #expect(try await c.terminals().filter { $0.id == t.id }.count == 1)
        let loops = try await c.loops()
        #expect(loops.map(\.terminal) == [t.id])
        #expect(loops.first?.check == "make lint" && loops.first?.maxAttempts == 2)
        await #expect(throws: V2Error.self) {
            try await c.startTask(workspace: "app", title: "X", loop: LoopSpec(check: "rm -rf /"))
        }
        await #expect(throws: V2Error.self) {
            try await c.startTask(workspace: "Personal", title: "X", loop: LoopSpec())
        }
        await #expect(throws: V2Error.self) { try await c.startTask(workspace: "app", title: " ") }
    }

    @Test(.timeLimit(.minutes(1)))
    func thePlanLinksTheTasksBrief() async throws {
        let c = try await open()
        let docs = try await c.readerList("t1", kind: .docs)
        let plan = try await c.readerOpen("t1", kind: .docs, path: "PLAN.md").content
        let href = try #require(plan.text?.firstMatch(of: /\]\(([^)]+)\)/)).1
        #expect(ReaderLink.document(String(href), from: plan.path, in: docs.entries) == ".muxa/TASK.md")
    }

    @Test(.timeLimit(.minutes(1)))
    func aTasksFolderHasAReader() async throws {
        let c = try await open()
        let terminals = try await c.terminals()
        let agent = try #require(terminals.first { $0.isTaskAgent })
        let docs = try await c.readerList(agent.id, kind: .docs)
        #expect(docs.entries.map(\.path) == ["PLAN.md", ".muxa/TASK.md", "output/qa/report.md"])
        #expect(docs.entries.map { $0.ignored == true } == [false, false, true])
        let (reader, plan) = try await c.readerOpen(agent.id, kind: .docs, path: "PLAN.md")
        #expect(plan.text?.hasPrefix("# Plan") == true)
        try await c.readerClose(reader)
        let changes = try await c.readerList(agent.id, kind: .changes)
        #expect(changes.entries.first?.status == "modified")
        let image = try await c.readerOpen(agent.id, kind: .images, path: "screenshots/login.png").content
        #expect(image.bytes?.prefix(4) == Data([0x89, 0x50, 0x4E, 0x47]))
        let shell = try #require(terminals.first { $0.name == "shell" })
        await #expect(throws: V2Error.self) { try await c.readerList(shell.id, kind: .docs) }
    }

    @Test(.timeLimit(.minutes(1)))
    func aReaderFolderComesAsAZipOfItsListedFiles() async throws {
        let c = try await open()
        let agent = try #require(try await c.terminals().first { $0.isTaskAgent })
        let zip = try await c.readerFolder(agent.id, folder: "screenshots")
        let files = Self.storedFiles(zip)
        #expect(files.map(\.name) == ["screenshots/login.png", "screenshots/session.png"])
        #expect(files.first?.data.prefix(4) == Data([0x89, 0x50, 0x4E, 0x47]))
        #expect(StoredZip.crc32(Data("123456789".utf8)) == 0xCBF4_3926)
        let all = Self.storedFiles(try await c.readerFolder(agent.id, folder: ""))
        #expect(all.map(\.name).contains("app/output/qa/report.md"))
        #expect(!all.map(\.name).contains("app/src/auth/session.ts"), "a diff is not a file of the folder")
        await #expect(throws: V2Error.self) { try await c.readerFolder(agent.id, folder: "screen") }
    }

    /// The names and bytes of a stored zip's local entries.
    private static func storedFiles(_ zip: Data) -> [(name: String, data: Data)] {
        let bytes = [UInt8](zip)
        func le(_ at: Int, _ n: Int) -> Int { (0..<n).reduce(0) { $0 | Int(bytes[at + $1]) << (8 * $1) } }
        var files: [(name: String, data: Data)] = []
        var at = 0
        while at + 30 <= bytes.count, le(at, 4) == 0x0403_4B50 {
            let size = le(at + 18, 4), nameLength = le(at + 26, 2), extra = le(at + 28, 2)
            let name = String(decoding: bytes[(at + 30)..<(at + 30 + nameLength)], as: UTF8.self)
            let start = at + 30 + nameLength + extra
            files.append((name, Data(bytes[start..<(start + size)])))
            at = start + size
        }
        return files
    }

    @Test(.timeLimit(.minutes(1)))
    func aLoopStartsAndStopsAndWatchersSeeIt() async throws {
        let c = try await open()
        try await c.watch()
        var events = c.events.makeAsyncIterator()
        let started = try await c.loopStart("t1", spec: LoopSpec(maxAttempts: 5))
        #expect(started.state == "armed" && started.maxAttempts == 5)
        #expect(await events.next() == .loops([started]))
        let stopped = try await c.loopStop("t1")
        #expect(stopped.state == "stopped" && stopped.reason == "user")
        #expect(try await c.loops() == [stopped])
        await #expect(throws: V2Error.self) { try await c.loopStart("t3") }
    }

    @Test(.timeLimit(.minutes(1)))
    func aChatNamesItsImagesAndTheHostGivesThem() async throws {
        let c = try await V2Client.open(DemoChannel(content: .chatWithImages), name: "test")
        let opened = try await c.chatOpen("t1")
        #expect(opened.images)
        let tools = opened.update.entries.compactMap { $0.tool?.images }
        #expect(tools.map(\.count) == [1, 2])
        for path in [try #require(tools[0][0].path), "./Output/board.png"] {
            #expect(try await c.chatImage(opened.chat, path: path).bytes?.starts(with: [0x89, 0x50, 0x4E, 0x47]) == true)
        }
        await #expect(throws: V2Error.refused(code: "bad-request", message: "The image is not on the host.")) {
            try await c.chatImage(opened.chat, path: "Output/draft.png")
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func aTasksChatShowsItsConversationAndPrompt() async throws {
        let c = try await open()
        let update = try await c.chatOpen("t2").update
        #expect(update.reset == true)
        #expect(update.entries.map(\.kind) == ["user", "assistant", "tool"])
        #expect(update.prompt?.options.map(\.label) == ["Allow", "Deny"])
        await #expect(throws: V2Error.self) { try await c.chatOpen("t3") }
    }

    @Test(.timeLimit(.minutes(1)))
    func workspacesListTheirReposChecksAndConnections() async throws {
        let c = try await open()
        let workspaces = try await c.workspaces()
        #expect(workspaces.map(\.name) == ["app", "Personal"])
        #expect(workspaces[0].repos == ["app", "docs"])
        #expect(workspaces[0].loop?.checks == .list(["make test", "make lint"]))
        #expect(workspaces[0].connections.filter(\.isDefault).map(\.name) == ["github", "linear"])
        #expect(workspaces[0].mcp.map(\.name) == ["docs"])
        #expect(workspaces[1].loop == nil && workspaces[1].connections.isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func approveClosesTheTaskAndWatchersSeeIt() async throws {
        let c = try await open()
        try await c.watch()
        var events = c.events.makeAsyncIterator()
        let inbox = try await c.inbox(.inboxApprove(item: "d1"))
        #expect(inbox.done.first?.id == "d1")
        #expect(!inbox.items.contains { $0.id == "d1" })
        #expect(await events.next() == .removed(terminal: "t1"))
        #expect(await events.next() == .removed(terminal: "t6"), "the Task's shell goes with it")
        #expect(await events.next() == .inbox(inbox))
        // t7 is pr-watch's talk, t8 its scan run, t9 scout's talk (ADR 0086).
        #expect(try await c.terminals().map(\.id) == ["t2", "t3", "t4", "t5", "t7", "t8", "t9"])
        await #expect(throws: V2Error.self) { try await c.inbox(.inboxApprove(item: "d2")) }
        do {
            _ = try await c.inbox(.inboxApprove(item: "nope"))
            Issue.record("approve on a missing item")
        } catch let V2Error.refused(code, _) {
            #expect(code == "not-found")
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func aTasksShellsStartAndCloseAndCloseTaskTakesThemAll() async throws {
        let c = try await open()
        let shell = try await c.taskShell("t1")
        #expect(shell.isTaskShell && shell.taskDir == "/demo/app-fix-login")
        _ = try await c.taskShell("t1")
        do {
            _ = try await c.taskShell("t1")
            Issue.record("three shells per Task")
        } catch let V2Error.refused(code, _) {
            #expect(code == "conflict")
        }
        await #expect(throws: V2Error.self) { try await c.closeTerminal("t1") }
        try await c.closeTerminal(shell.id)
        #expect(try await !c.terminals().contains { $0.id == shell.id })
        let inbox = try await c.inbox(.closeTask(terminal: "t1"))
        #expect(inbox.done.first?.id == "d1", "its Review item is Done")
        #expect(try await c.terminals().allSatisfy { $0.taskDir != "/demo/app-fix-login" })
    }

    @Test(.timeLimit(.minutes(1)))
    func anUploadGoesToTheTasksUploadsFolder() async throws {
        let c = try await open()
        #expect(try await c.upload(Data("log".utf8), name: "build.log", to: "t1") == ".muxa/uploads/build.log")
        #expect(try await c.upload(Data("log".utf8), name: "build.log", to: "t1") == ".muxa/uploads/build 2.log")
        await #expect(throws: V2Error.self) { try await c.upload(Data(), name: "../x", to: "t1") }
        await #expect(throws: V2Error.self) { try await c.upload(Data(), name: "x", to: "t4") }
    }

    @Test(.timeLimit(.minutes(1)))
    func approveAsksForForceWhenTheWorktreeHoldsWork() async throws {
        let c = try await open()
        do {
            _ = try await c.inbox(.inboxApprove(item: "d8"))
            Issue.record("d8's worktree holds work")
        } catch let V2Error.refused(code, message) {
            #expect(code == "would-lose-work")
            #expect(message.contains("uncommitted changes"))
        }
        #expect(try await c.terminals().contains { $0.id == "t2" }, "nothing closed")
        #expect(try await c.inbox().items.contains { $0.id == "d8" })
        let forced = try await c.inbox(.inboxApprove(item: "d8", worktree: .force))
        #expect(forced.done.first?.id == "d8")
        #expect(try await !c.terminals().contains { $0.id == "t2" })
    }

    @Test(.timeLimit(.minutes(1)))
    func workspacesSayWhoUsesEachConnectionAndServer() async throws {
        let c = try await open()
        let app = try #require(try await c.workspaces().first)
        // t7 and t9, the Bots' talks, are Task agents too (ADR 0083).
        #expect(app.connections[0].usedBy == UsedBy(
            routines: ["dependency-digest", "nightly-backup", "release-notes"], tasks: ["t1", "t2", "t7", "t9"]))
        #expect(app.connections[0].lastUsed == 1_764_000_000)
        #expect(app.connections[1].usedBy == UsedBy(
            routines: ["dependency-digest", "nightly-backup", "release-notes"], tasks: ["t1", "t2", "t7", "t9"]))
        // A named connection is ignored: every agent gets all of them (ADR 0075).
        let (t, _) = try await c.startTask(workspace: "app", title: "Triage", connections: ["linear"])
        #expect(t.labels["muxa.connections"] == #"["github","linear"]"#)
        #expect(t.labels["muxa.mcp"] == #"["docs"]"#)
        let after = try #require(try await c.workspaces().first)
        #expect(after.connections[1].usedBy.tasks == ["t1", "t2", "t7", "t9", t.id])
        #expect(after.mcp[0].usedBy.tasks == ["t1", "t2", "t7", "t9", t.id])
    }

    /// ADR 0117: a server Settings turns off reaches no new agent, and the
    /// listing says only what agents get.
    @Test(.timeLimit(.minutes(1)))
    func aServerThatIsOffReachesNoNewAgent() async throws {
        let c = try await open()
        let settings = try await c.settings()
        let app = try #require(settings.workspaces.first { $0.name == "app" })
        #expect(app.mcp.map(\.enabled) == [true, false])
        var docs = try #require(app.mcp.first)
        docs.enabled = false
        let after = try await c.settingsUpdate(revision: settings.revision, ops: [.mcpUpdate(workspace: "app", mcp: docs)])
        #expect(after.workspaces.first { $0.name == "app" }?.mcp.first?.enabled == false)
        let (t, _) = try await c.startTask(workspace: "app", title: "Triage")
        #expect(t.labels["muxa.mcp"] == nil)
        #expect(try await c.workspaces().first?.mcp.isEmpty == true)
    }

    @Test(.timeLimit(.minutes(1)))
    func requestChangesTypesTheCommentIntoTheAgent() async throws {
        let c = try await open()
        var events = c.events.makeAsyncIterator()
        let ch = try await c.attach("t1", cols: 80, rows: 24)
        _ = await events.next()
        _ = await events.next()
        await #expect(throws: V2Error.refused(code: "bad-request", message: "the comment is empty")) {
            try await c.inbox(.inboxRequestChanges(item: "d1", comment: " "))
        }
        let inbox = try await c.inbox(.inboxRequestChanges(item: "d1", comment: "Add a test"))
        #expect(inbox.done.first?.id == "d1")
        #expect(await events.next() == .output(channel: ch, bytes: Array("Add a test\r\n".utf8)))
        #expect(try await c.terminals().contains { $0.id == "t1" })
    }

    /// ADR 0122: any item of a Task takes a reply, but not while its agent is at a menu.
    @Test(.timeLimit(.minutes(1)))
    func aReplyIsRefusedAtAMenuAndWithoutATask() async throws {
        let c = try await open()
        for (item, code) in [("d8", "conflict"), ("d2", "bad-request")] {
            do {
                _ = try await c.inbox(.inboxRequestChanges(item: item, comment: "Go on"))
                Issue.record("a reply to \(item)")
            } catch let V2Error.refused(refused, _) {
                #expect(refused == code)
            }
        }
        #expect(try await c.inbox(.inbox).items.first { $0.id == "d1" }?.files == ["PLAN.md", "screenshots/login.png", "design/login.html", "test-results.txt"])
    }

    /// ADR 0121: an answer ends the wait; its item goes without being Done.
    @Test(.timeLimit(.minutes(1)))
    func anAnswerRemovesTheWaitingItem() async throws {
        let c = try await V2Client.open(DemoChannel(content: .asking), name: "test")
        let before = try await c.inbox(.inbox)
        #expect(before.items.first?.id == "d0" && before.items.first?.waiting == true)
        let ch = try await c.attach("t2", cols: 80, rows: 24)
        try await c.input(ch, Array("1".utf8))
        try await c.detach(ch)
        let after = try await c.inbox(.inbox)
        #expect(!after.items.contains { $0.id == "d0" } && !after.done.contains { $0.id == "d0" })
        #expect(try await c.terminals().first { $0.id == "t2" }?.status?.state == "working")
    }

    @Test(.timeLimit(.minutes(1)))
    func retryRunsWhatFailedAgain() async throws {
        let c = try await open()
        let routine = try await c.inbox(.inboxRetry(item: "d5"))
        #expect(routine.done.first?.id == "d5")
        let routines = try await c.routines().routines
        #expect(routines.first { $0.name == "nightly-backup" }?.runningSince != nil)
        let task = try await c.inbox(.inboxRetry(item: "d7"))
        #expect(task.done.first?.id == "d7")
        #expect(try await c.terminals().first { $0.id == "t2" }?.status?.state == "working")
        do {
            _ = try await c.inbox(.inboxRetry(item: "d1"))
            Issue.record("retry on a Review item")
        } catch let V2Error.refused(code, _) {
            #expect(code == "bad-request")
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func settingsShowTheWorkspacesWithoutSecrets() async throws {
        let c = try await open()
        let s = try await c.settings()
        #expect(s.revision == "1" && !s.readOnly && s.problem == nil)
        #expect(s.workspaces.map(\.name) == ["app", "Personal"])
        let app = s.workspaces[0]
        #expect(app.connections.map(\.secret) == [.set, .missing])
        #expect(app.mcp.map(\.name) == ["docs", "notes"] && app.mcp.map(\.enabled) == [true, false])
        #expect(app.routines.first?.instructionsText?.isEmpty == false)
        #expect(s.workers.map(\.name) == ["reviewer"])
    }

    /// ADR 0103: each subscription with its last report; one never used has none.
    @Test(.timeLimit(.minutes(1)))
    func subscriptionsShowTheirLastReport() async throws {
        let c = try await open()
        let usage = try await c.subscriptions()
        #expect(usage.map(\.name) == ["claude-personal", "claude-spare", "chatgpt"])
        #expect(usage[0].windows.map(\.usedPercent) == [82, 31])
        #expect(usage[0].windows.allSatisfy { !$0.hasReset() })
        #expect(usage[1].windows.isEmpty && usage[1].asOf == nil)
    }

    /// ADR 0103 §6: today's tokens, whose Task folders are the demo agents'.
    @Test(.timeLimit(.minutes(1)))
    func tokenUsageNamesTheTasksFolders() async throws {
        let c = try await open()
        let usage = try await c.tokenUsage()
        #expect(usage.workspaces.map(\.workspace) == ["app", "Personal"])
        #expect(usage.tasks.first?.dir == "/demo/app-fix-login")
        #expect(try await c.tokenUsage(day: "2026-11-01").day == "2026-11-01")
        #expect(TokenText.line(input: 1_200_000, cached: 0, output: 84_000) == "1.2M in · 84k out")
        #expect(TokenText.line(input: 950, cached: 12_400_000, output: 9_960) == "950 in · 10k out · 12M cached")
    }

    /// ADR 0103 §7: onboarding adopts app's env login, and a login terminal
    /// opens once per subscription.
    @Test(.timeLimit(.minutes(1)))
    func aFoundLoginIsAdoptedAndItsLoginTerminalOpensOnce() async throws {
        let c = try await open()
        #expect(try await c.settings().foundLogins == [FoundLogin(agent: "claude-code", workspace: "app")])
        let s = try await c.settingsUpdate(revision: "1", ops: [
            .subscriptionAdopt(workspace: "app", agent: "claude-code", name: "claude-app"),
        ])
        #expect(s.workspaces[0].subscriptions == ["claude-app"])
        #expect(!s.workspaces[0].agent.env.contains { $0.key == "CLAUDE_CONFIG_DIR" })
        #expect(s.foundLogins.isEmpty)
        let (t, existing) = try await c.loginStart("claude-app")
        #expect(!existing && t.labels["muxa.kind"] == "login" && t.labels["muxa.subscription"] == "claude-app")
        let (again, open) = try await c.loginStart("claude-app")
        #expect(open && again.id == t.id)
        await #expect(throws: V2Error.self) { _ = try await c.loginStart("nope") }
    }

    /// ADR 0103: a login is named once and Workspaces list it; one that a
    /// Workspace lists cannot go.
    @Test(.timeLimit(.minutes(1)))
    func subscriptionsAreAddedListedAndKeptWhileListed() async throws {
        let c = try await open()
        let before = try await c.settings()
        #expect(before.subscriptions.map(\.name) == ["claude-personal", "claude-spare", "chatgpt"])
        #expect(before.workspaces[1].subscriptions == ["claude-personal", "claude-spare", "chatgpt"])
        let after = try await c.settingsUpdate(revision: "1", ops: [
            .subscriptionAdd(subscription: SubscriptionSpec(name: "claude-work", agent: "claude-code",
                                                            home: "~/.claude-work")),
            .envUnset(workspace: "app", key: "CLAUDE_CONFIG_DIR"),
            .workspaceUpdate(workspace: "app", subscriptions: ["claude-work"]),
            .assistantUpdate(enabled: true, subscriptions: ["claude-spare"]),
        ])
        #expect(after.workspaces[0].subscriptions == ["claude-work"])
        #expect(after.assistant?.subscriptions == ["claude-spare"])
        await #expect(throws: V2Error.self) {
            _ = try await c.settingsUpdate(revision: after.revision, ops: [.subscriptionRemove(name: "claude-work")])
        }
        await #expect(throws: V2Error.self) {
            _ = try await c.settingsUpdate(revision: after.revision,
                                           ops: [.workspaceUpdate(workspace: "app", subscriptions: ["nope"])])
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func settingsUpdateAppliesTheOpsInOrder() async throws {
        let c = try await open()
        let after = try await c.settingsUpdate(revision: "1", ops: [
            .envSet(workspace: "app", key: "AAA", value: "v4lue"),
            .connectionAdd(workspace: "app", connection: ConnectionSpec(name: "sentry", env: "SENTRY_TOKEN"), secret: "s3cret"),
            .connectionAdd(workspace: "Personal", connection: ConnectionSpec(name: "mail", env: "MAIL_TOKEN")),
            .workspaceUpdate(workspace: "app", agentCommand: .clear, parkAfter: .set("12h")),
            .routineUpdate(workspace: "app", routine: RoutineSpec(name: "dependency-digest", instructions: "routines/d.md"),
                           instructionsText: "New text.\n"),
            .workspaceRemove(workspace: "Personal"),
        ])
        #expect(after.revision == "2")
        let app = try #require(after.workspaces.first)
        #expect(after.workspaces.map(\.name) == ["app"])
        #expect(app.agent.env == [EnvKey(key: "AAA"), EnvKey(key: "CLAUDE_CONFIG_DIR")])
        #expect(app.agent.command == nil && app.parkAfter == "12h")
        #expect(app.connections.first { $0.name == "sentry" }?.secret == .set)
        #expect(app.routines[0].instructionsText == "New text.\n")
        let raw = String(decoding: try Coding.plainEncoder.encode(after), as: UTF8.self)
        #expect(!raw.contains("s3cret") && !raw.contains("v4lue"))
        #expect(try await c.settings() == after)
    }

    @Test(.timeLimit(.minutes(1)))
    func aStaleRevisionIsAConflict() async throws {
        let c = try await open()
        _ = try await c.settingsUpdate(revision: "1", ops: [.envUnset(workspace: "app", key: "CLAUDE_CONFIG_DIR")])
        do {
            _ = try await c.settingsUpdate(revision: "1", ops: [.workspaceRemove(workspace: "app")])
            Issue.record("a stale revision applied")
        } catch let V2Error.refused(code, _) {
            #expect(code == "conflict")
        }
        #expect(try await c.settings().workspaces.map(\.name) == ["app", "Personal"])
    }

    @Test(.timeLimit(.minutes(1)))
    func aFailedOpChangesNothing() async throws {
        let c = try await open()
        let before = try await c.settings()
        do {
            _ = try await c.settingsUpdate(revision: "1", ops: [
                .envSet(workspace: "app", key: "AAA", value: "v"),
                .connectionSecret(workspace: "app", name: "nope", secret: "s3cret"),
            ])
            Issue.record("an unknown connection applied")
        } catch let V2Error.refused(code, message) {
            #expect(code == "bad-request")
            #expect(message.hasPrefix("ops[1] connection-secret: "))
            #expect(!message.contains("s3cret"))
        }
        await #expect(throws: V2Error.self) {
            try await c.settingsUpdate(revision: "1", ops: [.workspaceAdd(name: "app", root: "/x")])
        }
        #expect(try await c.settings() == before)
    }

    @Test func anUpdateReplacesEntriesByID() {
        let before = [ChatEntry(id: "a", kind: "user", text: "1"), ChatEntry(id: "b", kind: "tool")]
        let update = ChatUpdate(entries: [ChatEntry(id: "b", kind: "tool", text: "done"), ChatEntry(id: "c", kind: "notice")])
        #expect(update.applied(to: before).map(\.id) == ["a", "b", "c"])
        #expect(update.applied(to: before)[1].text == "done")
        #expect(ChatUpdate(reset: true, entries: []).applied(to: before).isEmpty)
    }

    @Test func placesDecodeFromTheLabel() {
        let t = Terminal(
            id: "t9", name: "Audit", live: true, status: nil,
            labels: ["muxa.places": #"[{"kind":"folder","path":"/w/tasks/a"},{"kind":"read","path":"/w/docs"}]"#],
            cols: 80, rows: 24)
        #expect(t.places == [Place(kind: .folder, path: "/w/tasks/a"), Place(kind: .read, path: "/w/docs")])
    }
}
