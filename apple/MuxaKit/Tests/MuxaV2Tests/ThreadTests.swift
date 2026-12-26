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
}
