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
        let (_, chat) = try await c.chatOpen(bot.id)
        #expect(chat.entries.map(\.kind) == ["user", "assistant", "user", "assistant"])
        await #expect(throws: V2Error.self) {
            _ = try await c.startTask(workspace: "app", title: "Talk", bot: WorkspaceBot.name)
        }
    }
}
