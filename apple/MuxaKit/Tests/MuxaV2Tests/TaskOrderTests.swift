import XCTest

@testable import MuxaV2

final class TaskOrderTests: XCTestCase {
    private let now: Int64 = 1_800_000_000_000
    private let minute: Int64 = 60_000

    private func task(_ id: String, _ state: String?, since: Int64? = nil, opened: Int64? = nil) -> Terminal {
        Terminal(id: id, name: id, live: true, status: state.map { TerminalStatus(state: $0, app: nil) },
                 labels: ["muxa.kind": "task", "muxa.role": "agent"], cols: 80, rows: 24,
                 stateSinceMs: since, openedMs: opened)
    }

    private func blocked(_ t: Terminal) -> Bool { t.status?.state == "blocked" }

    private func ids(_ list: [Terminal]) -> [String] { list.map(\.id) }

    func testATaskThatJustBecameDoneComesFirst() {
        let tasks = [task("a", "done", since: now - 60 * minute), task("b", "done", since: now - minute)]
        XCTAssertEqual(ids(TaskOrder.parts(tasks, nowMs: now, needsYou: blocked).rest), ["b", "a"])
    }

    func testAnOpenedTaskStaysRecentWhenItsStateChanges() {
        var t = task("a", "working", since: now - 10 * minute, opened: now - 5 * minute)
        let others = [task("b", "done", since: now - minute)]
        XCTAssertEqual(ids(TaskOrder.parts([t] + others, nowMs: now, needsYou: blocked).recent), ["a"])
        t.status = TerminalStatus(state: "done", app: nil)
        t.stateSinceMs = now
        let parts = TaskOrder.parts([t] + others, nowMs: now, needsYou: blocked)
        XCTAssertEqual(ids(parts.recent), ["a"])
        XCTAssertEqual(ids(parts.rest), ["b"])
    }

    func testNeedsYouIsNeverRecent() {
        let tasks = [task("a", "blocked", since: now - minute, opened: now - minute), task("b", "working", opened: now)]
        let parts = TaskOrder.parts(tasks, nowMs: now, needsYou: blocked)
        XCTAssertEqual(ids(parts.needsYou), ["a"])
        XCTAssertEqual(ids(parts.recent), ["b"])
        XCTAssertEqual(parts.rest, [])
    }

    func testRecentHasAWindowAndACap() {
        let old = task("old", "done", since: now - 600 * minute, opened: now - 9 * 60 * minute)
        let opened = (1...6).map { task("o\($0)", "working", since: now - 100 * minute, opened: now - Int64($0) * minute) }
        let parts = TaskOrder.parts([old] + opened, nowMs: now, needsYou: blocked)
        XCTAssertEqual(ids(parts.recent), ["o1", "o2", "o3", "o4", "o5"])
        XCTAssertEqual(ids(parts.rest), ["o6", "old"])
    }

    func testTasksWithoutATimeComeLastInTheServersOrder() {
        let tasks = [task("x", nil), task("a", "done", since: now - minute), task("y", nil)]
        XCTAssertEqual(ids(TaskOrder.newestFirst(tasks)), ["a", "x", "y"])
    }

    func testTimesDecodeFromTheWire() throws {
        let data = Data(#"{"id":"t1","live":true,"labels":{},"cols":80,"rows":24,"state_since_ms":5,"opened_ms":7}"#.utf8)
        let d = JSONDecoder()
        d.keyDecodingStrategy = .convertFromSnakeCase
        let t = try d.decode(Terminal.self, from: data)
        XCTAssertEqual(t.stateSinceMs, 5)
        XCTAssertEqual(t.openedMs, 7)
    }
}
