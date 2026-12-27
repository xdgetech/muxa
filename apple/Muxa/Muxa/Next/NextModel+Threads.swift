import MuxaV2

/// A Task list's rows of one Thread; `thread` only when the Thread has several
/// Tasks, so a Task on its own looks as it did (ADR 0123).
struct ThreadRows: Identifiable {
    let id: String
    let thread: WorkThread?
    var tasks: [Terminal]
}

/// What opens the Thread sheet: the Thread's qualified id.
struct ThreadLink: Identifiable, Equatable {
    let id: String
}

extension NextModel {
    /// The Thread of the Task whose agent is, or was, `terminal`. Ids are
    /// qualified by the host, as terminal ids are.
    func thread(of terminal: String) -> WorkThread? {
        guard let (c, raw) = resolve(terminal) else { return nil }
        return c.threads.first { $0.tasks.contains { $0.terminal == raw } }.map { qualified($0, c) }
    }

    func thread(_ id: String) -> WorkThread? {
        guard let (c, raw) = resolve(id) else { return nil }
        return c.threads.first { $0.id == raw }.map { qualified($0, c) }
    }

    /// Goes up when a Thread of the host of `id` changes, its log too.
    func threadsChanged(_ id: String) -> Int { resolve(id)?.0.threadsChanged ?? 0 }

    /// `tasks` in their order, with a Thread's Tasks moved up to its first one.
    func threadRows(_ tasks: [Terminal]) -> [ThreadRows] {
        var rows: [ThreadRows] = []
        for t in tasks {
            let thread = thread(of: t.id).flatMap { $0.tasks.count > 1 ? $0 : nil }
            if let thread, let at = rows.firstIndex(where: { $0.id == thread.id }) {
                rows[at].tasks.append(t)
            } else {
                rows.append(ThreadRows(id: thread?.id ?? t.id, thread: thread, tasks: [t]))
            }
        }
        return rows
    }

    /// The Thread's log, the oldest first; nil when the host refused, with `requestError` set.
    func threadLog(_ id: String) async -> [ThreadEntry]? {
        var log: [ThreadEntry]?
        await run(on: id) { c, client, raw in
            log = try await client.thread(raw).log.map { e in
                var e = e
                e.terminal = e.terminal.map { self.qualify($0, c.key) }
                return e
            }
        }
        return log
    }

    /// Done closes the Thread's Tasks (ADR 0131). Like `closeTask`, work that
    /// would be lost stops it and the message comes back.
    func setThread(_ id: String, done: Bool, force: Bool = false) async -> String? {
        var wouldLoseWork: String?
        await run(on: id) { _, client, raw in
            do {
                try await client.setThread(raw, done: done, force: force)
            } catch V2Error.refused(let code, let message) where code == "would-lose-work" {
                wouldLoseWork = message
            }
        }
        return wouldLoseWork
    }

    /// The Projects a Thread can move to: those of its Workspace.
    func projects(for thread: WorkThread) -> [ProjectSpec] {
        resolve(thread.id)?.0.workspaceList.first { $0.name == thread.workspace }?.projects ?? []
    }

    func moveThread(_ id: String, to project: String?) async {
        await run(on: id) { _, client, raw in try await client.moveThread(raw, to: project) }
    }

    /// The Thread of an item whose plan waits for the user.
    func planToAnswer(_ item: InboxItem) -> WorkThread? {
        guard item.kind == .decide, let thread = item.thread.flatMap({ thread($0) }), thread.plan?.answer != nil else { return nil }
        return thread
    }

    /// Approves the plan as `thread` shows it, or lets one that asks go on; false when the host refused.
    func approvePlan(_ thread: WorkThread) async -> Bool {
        guard let revision = thread.plan?.revision else { return false }
        var ok = false
        await run(on: thread.id) { _, client, raw in
            try await client.approvePlan(raw, revision: revision)
            ok = true
        }
        return ok
    }

    func stopPlan(_ id: String) async -> Bool {
        var ok = false
        await run(on: id) { _, client, raw in
            try await client.stopPlan(raw)
            ok = true
        }
        return ok
    }

    func qualified(_ t: WorkThread, _ c: HostConnection) -> WorkThread {
        var t = t
        t.id = qualify(t.id, c.key)
        for i in t.tasks.indices { t.tasks[i].terminal = qualify(t.tasks[i].terminal, c.key) }
        if var plan = t.plan {
            for i in plan.steps.indices { plan.steps[i].terminal = plan.steps[i].terminal.map { qualify($0, c.key) } }
            t.plan = plan
        }
        return t
    }
}
