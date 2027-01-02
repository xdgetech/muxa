import Foundation
import Testing
@testable import MuxaV2

/// Threads (ADR 0123) on the demo server.
struct ThreadTests {
    @Test(.timeLimit(.minutes(1)))
    func aTaskJoinsAThreadAndTheLastOneClosesIt() async throws {
        let c = try await V2Client.open(DemoChannel(), name: "test")
        let (one, _) = try await c.startTask(workspace: "app", title: "One", goal: "Fix it")
        let mine = try #require(try await c.threads().first)
        #expect(mine.title == "One" && mine.tasks.map(\.terminal) == [one.id])
        let (two, _) = try await c.startTask(workspace: "app", title: "Two", thread: mine.id)
        _ = try await c.inbox(.closeTask(terminal: one.id))
        #expect(try await c.thread(mine.id).thread.isDone == false)
        _ = try await c.inbox(.closeTask(terminal: two.id))
        let record = try await c.thread(mine.id)
        #expect(record.thread.isDone)
        #expect(record.log.map(\.kind) == ["task", "task", "closed", "closed"])
        #expect(record.log.first?.text == "Fix it")
        try await c.setThread(mine.id, done: false)
        #expect(try await c.threads().first?.isDone == false)
        await #expect(throws: V2Error.self) {
            _ = try await c.startTask(workspace: "app", title: "Three", thread: "th99")
        }
    }

    /// Done closes the Tasks (ADR 0131), and asks before it stops an agent.
    @Test(.timeLimit(.minutes(1)))
    func aDoneThreadClosesItsTasksAfterItAsks() async throws {
        let c = try await V2Client.open(DemoChannel(), name: "test")
        let (one, _) = try await c.startTask(workspace: "app", title: "One")
        let mine = try #require(try await c.threads().first)
        do {
            try await c.setThread(mine.id, done: true)
            Issue.record("a working agent stopped without a question")
        } catch V2Error.refused(let code, let message) {
            #expect(code == "would-lose-work")
            #expect(message == "\"One\": its agent still works")
        }
        #expect(try await c.terminals().contains { $0.id == one.id })
        #expect(try await c.thread(mine.id).thread.isDone == false)
        try await c.setThread(mine.id, done: true, force: true)
        #expect(try await c.terminals().contains { $0.id == one.id } == false)
        let record = try await c.thread(mine.id)
        #expect(record.thread.isDone && record.thread.tasks.allSatisfy(\.isClosed))
        #expect(record.log.map(\.kind) == ["task", "closed"])
        try await c.setThread(mine.id, done: false)
        #expect(try await c.terminals().contains { $0.id == one.id } == false)
    }

    /// A Project (ADR 0126) comes from the request or the repo, and a Thread can move.
    @Test(.timeLimit(.minutes(1)))
    func aThreadBelongsToAProject() async throws {
        let c = try await V2Client.open(DemoChannel(), name: "test")
        let revision = try await c.settings().revision
        _ = try await c.settingsUpdate(revision: revision, ops: [
            .projectAdd(workspace: "app", project: ProjectSpec(name: "Shop", repos: ["app"])),
            .projectAdd(workspace: "app", project: ProjectSpec(name: "Tax")),
        ])
        #expect(try await c.workspaces().first?.projects.map(\.name) == ["Shop", "Tax"])
        _ = try await c.startTask(workspace: "app", title: "Cart", places: [.branch(repo: "app", branch: "cart")])
        let cart = try #require(try await c.threads().first)
        #expect(cart.project == "Shop")
        _ = try await c.startTask(workspace: "app", title: "Invoices", project: "Tax")
        #expect(try await c.threads().first?.project == "Tax")
        try await c.moveThread(cart.id, to: nil)
        #expect(try await c.thread(cart.id).thread.project == nil)
        await #expect(throws: V2Error.self) { try await c.moveThread(cart.id, to: "Gone") }
    }

    /// A plan (ADR 0125) starts nothing before the user approves the one they saw.
    @Test(.timeLimit(.minutes(1)))
    func aPlanStartsAfterItsApproval() async throws {
        let c = try await V2Client.open(DemoChannel(), name: "test")
        _ = try await c.workspaceMessage("Plan the passkey login.", to: "app")
        let item = try #require(try await c.inbox().items.first)
        let id = try #require(item.thread)
        #expect(item.kind == .decide && item.terminal == nil)
        _ = try await c.inbox(.inboxRequestChanges(item: item.id, comment: "Smaller steps"))
        let plan = try #require(try await c.thread(id).thread.plan)
        #expect(plan.isProposed && plan.revision == 2 && plan.steps.count == 2)
        #expect(try await c.thread(id).thread.tasks.isEmpty)
        await #expect(throws: V2Error.self) { try await c.approvePlan(id, revision: 1) }
        try await c.approvePlan(id, revision: 2)
        let thread = try await c.thread(id).thread
        #expect(thread.plan?.state == "active" && thread.plan?.steps.map(\.state) == ["working", "waiting"])
        #expect(thread.tasks.map(\.terminal) == [thread.plan?.steps[0].terminal])
        #expect(try await c.inbox().items.contains { $0.thread == id } == false)
        try await c.stopPlan(id)
        #expect(try await c.thread(id).thread.plan?.state == "stopped")
    }

    /// The Workspace Bot (ADR 0124): the first message starts it and a Task,
    /// the next one about the Thread goes to that Task.
    @Test(.timeLimit(.minutes(1)))
    func aMessageStartsATaskAndTheNextOneChangesIt() async throws {
        let c = try await V2Client.open(DemoChannel(), name: "test")
        #expect(try await c.workspaceBots().isEmpty)
        let bot = try await c.workspaceMessage("The login fails after an hour.", to: "app")
        #expect(bot.isWorkspaceBot)
        let started = try #require(try await c.workspaceBots().first?.actions.first)
        #expect(started.kind == "start-task" && started.error == nil)
        let thread = try #require(started.thread)
        #expect(try await c.thread(thread).thread.tasks.first?.byBot == true)

        let again = try await c.workspaceMessage("Add a test.", to: "app", thread: thread)
        #expect(again.id == bot.id)
        let actions = try #require(try await c.workspaceBots().first?.actions)
        #expect(actions.map(\.kind) == ["start-task", "reply"])
        #expect(actions[1].terminal == started.terminal)
        #expect(try await c.thread(thread).log.map(\.kind) == ["task", "message", "message", "bot-reply"])
        let chat = try await c.chatOpen(bot.id).update
        #expect(chat.entries.map(\.kind) == ["user", "assistant", "user", "assistant"])
        await #expect(throws: V2Error.self) {
            _ = try await c.startTask(workspace: "app", title: "Talk", bot: WorkspaceBot.name)
        }
    }

    /// The Bot's answer is unread where the user wrote until they open that place (ADR 0141).
    @Test(.timeLimit(.minutes(1)))
    func anAnswerIsUnreadUntilItsPlaceIsOpened() async throws {
        var content = DemoContent.standard
        content.botThinks = .milliseconds(50)
        let c = try await V2Client.open(DemoChannel(content: content), name: "test")
        func talks() async throws -> [BotTalk] { try await c.workspaceBots().first?.talks ?? [] }
        func wait(for want: [BotTalk]) async throws {
            while try await talks() != want { try await Task.sleep(for: .milliseconds(5)) }
        }
        _ = try await c.workspaceMessage("What is left?", to: "app", project: "Launch")
        _ = try await c.workspaceMessage("And here?", to: "app", thread: "th1", project: "Launch")
        #expect(try await talks() == [BotTalk(project: "Launch", state: "working"), BotTalk(thread: "th1", state: "queued")])
        try await wait(for: [BotTalk(project: "Launch", state: "unread"), BotTalk(thread: "th1", state: "unread")])
        try await c.workspaceRead("app", project: "Launch", thread: nil)
        #expect(try await talks() == [BotTalk(thread: "th1", state: "unread")])
        try await c.workspaceRead("app", project: nil, thread: "th1")
        #expect(try await talks().isEmpty)
        await c.close()
    }

    /// A Project's Chat shows only its own actions, also when newer ones are elsewhere (ADR 0141).
    @Test
    func aProjectShowsItsOwnActions() {
        func thread(_ id: String, _ project: String?) -> WorkThread {
            var new = WorkThread(id: id, workspace: "app", title: id, created: 0)
            new.project = project
            return new
        }
        func act(_ title: String, thread: String? = nil, project: String? = nil) -> WorkspaceBotAction {
            WorkspaceBotAction(at: 0, kind: "start-task", title: title, thread: thread, project: project)
        }
        let actions = [
            act("m1", thread: "m"), act("m2", thread: "m"), act("refused", project: "muxa"), act("m3", thread: "m"), act("free", thread: "f"),
            act("j1", thread: "j"), act("j2", thread: "j"), act("j3", thread: "j"), act("unknown"),
        ]
        var threads = [thread("m", "muxa"), thread("j", "Jewelry"), thread("f", nil)]
        func titles(_ scope: BotScope) -> [String] { actions.newest(3, in: scope, threads: threads).map(\.title) }
        #expect(titles(.project("muxa")) == ["m3", "refused", "m2"])
        #expect(titles(.project("Jewelry")) == ["j3", "j2", "j1"])
        #expect(titles(.project(nil)) == ["free"])
        #expect(titles(.thread("m")) == ["m3", "m2", "m1"])
        #expect(titles(.workspace) == ["unknown", "j3", "j2"])
        // Moved to another Project, its actions move with it.
        threads[0].project = "Jewelry"
        #expect(titles(.project("muxa")) == ["refused"])
        #expect(titles(.project("Jewelry")) == ["j3", "j2", "j1"])
    }

    @Test
    func aHostBeforeTalksAndAStateFromANewerOneStillDecode() throws {
        func bot(_ json: String) throws -> WorkspaceBot { try JSONDecoder().decode(WorkspaceBot.self, from: Data(json.utf8)) }
        #expect(try bot(#"{"workspace":"app","actions":[]}"#).talks == nil)
        let newer = try bot(#"{"workspace":"app","actions":[],"talks":[{"state":"dreaming"},{"project":"P","state":"waiting"}]}"#)
        #expect(newer.talks?.map(\.known) == [nil, .waiting])
        #expect([.unread, .working].mostUrgent == .working)
        #expect([BotTalk.State]().mostUrgent == nil)
    }

    /// A message without a place (ADR 0128): the host sends it, or the user picks.
    @Test(.timeLimit(.minutes(1)))
    func aMessageFindsItsPlace() async throws {
        let c = try await V2Client.open(DemoChannel(), name: "test")
        #expect(try await c.filings().isEmpty)
        let sent = try await c.fileMessage("Write the launch letter")
        #expect(sent.isSent && sent.place == FilingPlace(workspace: "Personal", project: "Launch"))
        #expect(try await c.threads().first?.project == "Launch")

        let asks = try await c.fileMessage("Tidy up somewhere")
        #expect(asks.state == "choose" && asks.choices.map(\.workspace) == ["app", "Personal"])
        let picked = try await c.sendFiling(asks.id, to: FilingPlace(workspace: "app"))
        #expect(picked.isSent && picked.terminal != nil && picked.choices.isEmpty)
        #expect(try await c.threads().first?.workspace == "app")
        try await c.dropFiling(asks.id)
        #expect(try await c.filings().map(\.id) == [sent.id])
        await #expect(throws: V2Error.self) { _ = try await c.sendFiling("gone", to: FilingPlace(workspace: "app")) }
    }

    /// Images go to the Bot, and wait with a message that has no place yet (ADR 0134).
    @Test(.timeLimit(.minutes(1)))
    func aBotGetsTheImagesOfAMessage() async throws {
        let c = try await V2Client.open(DemoChannel(), name: "test")
        #expect(try await c.workspaceBotList().takes == .files)
        let image = try await c.messageImage(Data([1]), name: "login.png")
        #expect(image.hasPrefix("login-") && image.hasSuffix(".png"))
        let bot = try await c.workspaceMessage("It is cut off.", to: "app", images: [image])
        let chat = try await c.chatOpen(bot.id).update
        #expect(chat.entries.first?.text == "It is cut off.\n\nImage: .muxa/uploads/\(image)")

        let asks = try await c.fileMessage("Tidy up somewhere", images: [image])
        #expect(asks.state == "choose" && asks.images == [image])
        #expect(try await c.sendFiling(asks.id, to: FilingPlace(workspace: "app")).isSent)
        await #expect(throws: V2Error.self) { _ = try await c.workspaceMessage("x", to: "app", images: ["gone.png"]) }
    }

    /// The Bot's answer to one message, also to the one that started it.
    @Test func theAnswerToAMessageIsTheLastTextBeforeTheNextOne() {
        func e(_ id: String, _ kind: String, _ text: String?) -> ChatEntry { ChatEntry(id: id, kind: kind, text: text) }
        let first = [e("1", "user", "Read .muxa/bot.md."), e("2", "assistant", "Looking."), e("3", "tool", nil), e("4", "assistant", "Started it.")]
        #expect(ChatEntry.answer(to: "Fix the login", in: first) == "Started it.")
        let more = first + [e("5", "user", "Add a test")]
        #expect(ChatEntry.answer(to: "Add a test", in: more) == nil)
        #expect(ChatEntry.answer(to: "Not there yet", in: more) == nil)
        #expect(ChatEntry.answer(to: "Add a test", in: more + [e("6", "assistant", "Done.")]) == "Done.")
    }

    /// The outputs of a review open from its Thread, also after Approve (ADR 0132).
    @Test(.timeLimit(.minutes(1)))
    func aThreadsOutputsOpenAfterItsTaskClosed() async throws {
        let c = try await V2Client.open(DemoChannel(), name: "test")
        let record = try await c.thread("th1")
        let outputs = try #require(record.newestOutputs.first)
        #expect(outputs.terminal == "t1" && outputs.links?.first?.title == "PR 42")
        #expect(record.lastWord()?.kind == "review" && record.lastWord(of: "t9") == nil)
        _ = try await c.inbox(.inboxApprove(item: "d1", worktree: nil))
        for path in try #require(outputs.files) {
            let file = try await c.threadOutput("th1", terminal: "t1", path: path)
            #expect(OutputKind(path: path) == .image ? file.bytes != nil : file.text != nil)
        }
        await #expect(throws: V2Error.self) { _ = try await c.threadOutput("th1", terminal: "t1", path: ".muxa/TASK.md") }
        #expect(try await c.thread("th2").newestOutputs.isEmpty)
    }

    /// A message to a Task (ADR 0132) starts a paused agent again, and stays in the log.
    @Test(.timeLimit(.minutes(1)))
    func aMessageToATaskIsLoggedAndEndsItsPause() async throws {
        let c = try await V2Client.open(DemoChannel(), name: "test")
        let (task, _) = try await c.startTask(workspace: "app", title: "One", goal: "Fix it")
        let id = try #require(try await c.threads().first?.id)
        #expect(try await c.taskMessage("Add a test", to: task.id).id == task.id)
        #expect(try await c.chatOpen(task.id).update.entries.first?.text == "Add a test")
        _ = try await c.pauseTask(task.id)
        let again = try await c.taskMessage("Go on", to: task.id)
        #expect(again.id != task.id && again.live)
        let record = try await c.thread(id)
        #expect(record.thread.tasks.map(\.terminal) == [again.id])
        #expect(record.log.filter { $0.kind == "reply" }.map(\.text) == ["Add a test", "Go on"])
        await #expect(throws: V2Error.self) { _ = try await c.taskMessage("Hello", to: "t99") }
    }
}
