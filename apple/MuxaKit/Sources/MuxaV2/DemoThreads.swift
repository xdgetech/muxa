import Foundation

/// The demo server's Threads, by the host's rules (ADR 0123).
struct DemoThreads {
    private(set) var records: [ThreadRecord] = []

    init(terminals: [Terminal], paused: [Paused], said: [String: [ThreadEntry]], reviews: [InboxItem]) {
        for t in terminals + paused.map(\.terminal) where t.isTaskAgent && t.bot == nil {
            start(t, in: nil, goal: nil)
            for e in said[t.id] ?? [] { self.said(t.id, e.kind, e.text) }
        }
        for r in reviews where r.kind == .review { reviewed(r) }
    }

    /// The newest first.
    var list: [WorkThread] { records.reversed().map(\.thread) }

    func record(_ id: String) -> ThreadRecord? { records.first { $0.thread.id == id } }

    mutating func start(_ t: Terminal, in thread: String?, goal: String?, byBot: Bool = false, project: String? = nil,
                        agent: String? = nil) {
        guard find(t.id) == nil else { return }
        let title = t.taskTitle ?? t.name ?? "Task"
        var at = records.firstIndex { $0.thread.id == thread }
        if at == nil {
            var new = WorkThread(id: "th\(records.count + 1)", workspace: t.labels["muxa.workspace"], title: title, created: now)
            new.project = project
            new.agent = agent
            records.append(ThreadRecord(thread: new, log: []))
            at = records.count - 1
        }
        guard let at else { return }
        records[at].thread.done = nil
        records[at].thread.tasks.append(ThreadTask(terminal: t.id, title: title, dir: t.taskDir, byBot: byBot ? true : nil))
        log(at, "task", goal ?? title, t.id)
    }

    mutating func move(_ old: String, to new: String) {
        guard let (r, t) = find(old) else { return }
        if records[r].thread.tasks.contains(where: { $0.terminal == new }) {
            records[r].thread.tasks.remove(at: t)
        } else {
            records[r].thread.tasks[t].terminal = new
        }
        for i in (records[r].outputs ?? []).indices where records[r].outputs?[i].terminal == old {
            records[r].outputs?[i].terminal = new
        }
    }

    mutating func said(_ terminal: String, _ kind: String, _ text: String?) {
        guard let (r, _) = find(terminal) else { return }
        log(r, kind, text, terminal)
    }

    /// What a review names replaces what the Task's last one named (ADR 0132).
    mutating func reviewed(_ item: InboxItem) {
        guard let terminal = item.terminal, let (r, _) = find(terminal) else { return }
        var outputs = (records[r].outputs ?? []).filter { $0.terminal != terminal }
        if item.files?.isEmpty == false || item.links?.isEmpty == false {
            outputs.append(TaskOutputs(terminal: terminal, at: now, files: item.files, links: item.links))
        }
        records[r].outputs = outputs
    }

    mutating func close(_ terminal: String, _ kind: String) {
        guard let (r, t) = find(terminal) else { return }
        records[r].thread.tasks[t].closed = true
        records[r].thread.done = records[r].thread.tasks.allSatisfy(\.isClosed) ? true : nil
        log(r, kind, nil, terminal)
    }

    mutating func note(_ id: String, _ kind: String, _ text: String) {
        guard let at = records.firstIndex(where: { $0.thread.id == id }) else { return }
        records[at].log.append(ThreadEntry(at: now, kind: kind, text: text))
    }

    /// A plan of two steps, as the demo's Bot splits any work.
    mutating func propose(_ title: String, workspace: String, repo: String, goal: String, project: String?,
                          agent: String? = nil) -> String {
        let id = "th\(records.count + 1)"
        func place(_ branch: String) -> PlanPlace { PlanPlace(kind: "branch", repo: repo, branch: branch) }
        let steps = [
            PlanStep(id: "change", title: "Make the change", goal: goal, place: place("bot/change"), agent: agent),
            PlanStep(id: "tests", title: "Add the tests", goal: "Cover the change:\n\n- the **happy path**\n- an expired session", place: place("bot/tests"), after: ["change"],
                     agent: agent),
        ]
        var new = WorkThread(id: id, workspace: workspace, title: title, created: now)
        new.project = project
        new.agent = agent
        new.plan = ThreadPlan(state: "proposed", revision: 1, summary: "The change first, then its tests.", steps: steps)
        records.append(ThreadRecord(thread: new, log: []))
        return id
    }

    mutating func editPlan(_ id: String, _ change: (inout ThreadPlan) -> Void) {
        guard let at = records.firstIndex(where: { $0.thread.id == id }), var plan = records[at].thread.plan else { return }
        change(&plan)
        records[at].thread.plan = plan
    }

    func thread(of terminal: String) -> String? { find(terminal).map { records[$0.0].thread.id } }

    mutating func setProject(_ id: String, _ project: String?) {
        guard let at = records.firstIndex(where: { $0.thread.id == id }) else { return }
        records[at].thread.project = project
    }

    /// False when there is no such Thread.
    mutating func setDone(_ id: String, _ done: Bool) -> Bool {
        guard let at = records.firstIndex(where: { $0.thread.id == id }) else { return false }
        records[at].thread.done = done ? true : nil
        return true
    }

    private var now: Int64 { Int64(Date.now.timeIntervalSince1970) }

    private mutating func log(_ at: Int, _ kind: String, _ text: String?, _ terminal: String) {
        records[at].log.append(ThreadEntry(at: now, kind: kind, text: text, terminal: terminal))
    }

    private func find(_ terminal: String) -> (Int, Int)? {
        for (r, record) in records.enumerated() {
            if let t = record.thread.tasks.firstIndex(where: { $0.terminal == terminal }) { return (r, t) }
        }
        return nil
    }
}
