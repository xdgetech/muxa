import MuxaV2

/// The Threads of one Project, or of none, as Work lists them (ADR 0127).
struct WorkGroup: Identifiable {
    /// Nil: the Threads without a Project.
    let project: String?
    let threads: [WorkThread]

    var id: String { project ?? "" }
}

extension NextModel {
    /// Every Workspace Work can show, in each host's order.
    var workPlaces: [WorkspaceBotPlace] {
        shown.flatMap { c in c.workspaceList.map { WorkspaceBotPlace(host: c.key, workspace: $0.name) } }
    }

    func workTitle(_ p: WorkspaceBotPlace) -> String {
        showsMarks ? "\(p.workspace) · \(title(p.host))" : p.workspace
    }

    /// The Workspace's open Threads by Project, in the Projects' order; those without one last.
    func workGroups(in place: WorkspaceBotPlace) -> [WorkGroup] {
        let groups = Dictionary(grouping: openThreads(in: place), by: \.project)
        let known = connections[place.host]?.workspaceList.first { $0.name == place.workspace }?.projects.map(\.name) ?? []
        // A Thread keeps the name of a Project that was removed.
        let removed = groups.keys.compactMap { $0 }.filter { !known.contains($0) }.sorted()
        return ((known + removed).map(Optional.some) + [nil]).compactMap { name in
            groups[name].map { WorkGroup(project: name, threads: urgentFirst($0)) }
        }
    }

    func doneThreads(in place: WorkspaceBotPlace) -> [WorkThread] {
        guard let c = connections[place.host] else { return [] }
        return c.threads.filter { $0.isDone && $0.workspace == place.workspace }.map { qualified($0, c) }
    }

    /// Tasks Work cannot show in a Thread: an older host has none, and a Thread may lack a Workspace.
    var tasksOutsideWork: [Terminal] {
        let places = Set(workPlaces)
        return focusTasks.filter { t in
            guard let thread = thread(of: t.id), !thread.isDone, let workspace = thread.workspace,
                  let host = hostRef(of: t.id) else { return true }
            return !places.contains(WorkspaceBotPlace(host: host, workspace: workspace))
        }
    }

    /// What the Thread waits for: the user, an agent, or nothing.
    func workState(_ thread: WorkThread) -> TaskState {
        if thread.isDone { return .done }
        let ids = Set(thread.tasks.filter { !$0.isClosed }.map(\.terminal))
        let asks = inbox.items.contains { i in
            i.thread == thread.id || i.terminal.map(ids.contains) == true
        }
        let states = focusTasks.filter { ids.contains($0.id) }.map(taskState)
        if asks || thread.plan?.answer != nil || states.contains(.needsYou) { return .needsYou }
        if states.contains(.working) { return .working }
        return !states.isEmpty && states.allSatisfy { $0 == .paused } ? .paused : .idle
    }

    /// How many open Threads of the Workspace wait for the user.
    func waitingCount(in place: WorkspaceBotPlace) -> Int {
        openThreads(in: place).filter { workState($0) == .needsYou }.count
    }

    /// The order inside each state is kept: the newest first.
    private func urgentFirst(_ threads: [WorkThread]) -> [WorkThread] {
        let states = Dictionary(threads.map { ($0.id, workState($0)) }) { a, _ in a }
        return [TaskState.needsYou, .working, .idle, .paused].flatMap { s in threads.filter { states[$0.id] == s } }
    }
}
