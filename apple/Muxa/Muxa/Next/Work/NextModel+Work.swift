import MuxaV2

/// A Project of a Workspace, or that Workspace's work without one (ADR 0128).
struct ProjectPlace: Hashable {
    let at: WorkspaceBotPlace
    let project: String?

    /// Names it in accessibility identifiers.
    var tag: String { project ?? "none.\(at.workspace)" }
}

/// A Project as the list shows it, with its open Threads.
struct ProjectGroup: Identifiable {
    let place: ProjectPlace
    /// Nil for work without a Project, and for a Project that was removed.
    let spec: ProjectSpec?
    let threads: [WorkThread]

    var id: ProjectPlace { place }
}

/// What waits for the user in a Thread. Each thing is here once.
struct ThreadWaits {
    var items: [InboxItem] = []
    /// Agents that ask, without a Blocked item that shows it.
    var agents: [Terminal] = []
    /// The plan waits and no item answers it.
    var plan = false

    var count: Int { items.count + agents.count + (plan ? 1 : 0) }
}

extension NextModel {
    /// Every Workspace the Projects tab can show, in each host's order.
    var workPlaces: [WorkspaceBotPlace] {
        shown.flatMap { c in c.workspaceList.map { WorkspaceBotPlace(host: c.key, workspace: $0.name) } }
    }

    func workTitle(_ p: WorkspaceBotPlace) -> String {
        showsMarks ? "\(p.workspace) · \(title(p.host))" : p.workspace
    }

    /// The Projects of every Workspace, then the work without one (ADR 0128).
    var projectGroups: [ProjectGroup] {
        let all = workPlaces.flatMap(projectGroups(in:))
        return all.filter { $0.place.project != nil } + all.filter { $0.place.project == nil }
    }

    private func projectGroups(in at: WorkspaceBotPlace) -> [ProjectGroup] {
        let open = Dictionary(grouping: openThreads(in: at), by: \.project)
        let specs = projectSpecs(in: at)
        // A Thread keeps the name of a Project that was removed.
        let removed = open.keys.compactMap { $0 }.filter { name in !specs.contains { $0.name == name } }.sorted()
        var groups = specs.map { ProjectGroup(place: ProjectPlace(at: at, project: $0.name), spec: $0, threads: urgentFirst(open[$0.name] ?? [])) }
        groups += removed.map { ProjectGroup(place: ProjectPlace(at: at, project: $0), spec: nil, threads: urgentFirst(open[$0] ?? [])) }
        let none = ProjectPlace(at: at, project: nil)
        // The only way to a Workspace's work when it has no Projects, and to a talk about no Project.
        if open[nil] != nil || groups.isEmpty || !doneThreads(in: none).isEmpty || talk(at: none) != nil {
            groups.append(ProjectGroup(place: none, spec: nil, threads: urgentFirst(open[nil] ?? [])))
        }
        return groups
    }

    func projectSpecs(in at: WorkspaceBotPlace) -> [ProjectSpec] {
        connections[at.host]?.workspaceList.first { $0.name == at.workspace }?.projects ?? []
    }

    /// Points Settings at the Workspace; the Mac opens the window itself.
    func openSettings(of p: WorkspaceBotPlace, _ nav: NextNavigation) {
        scopeKey = p.host
        nav.settingsRequest = .workspace(p.workspace)
        #if !os(macOS)
        nav.focus = false
        nav.tab = .hosts
        #endif
    }

    /// Work without a Project is named after its Workspace while that has no Projects.
    func title(_ p: ProjectPlace) -> String {
        p.project ?? (projectSpecs(in: p.at).isEmpty ? p.at.workspace : "Without a Project")
    }

    /// The Workspace, only when there are several and it is not the title already.
    func workspaceLabel(_ p: ProjectPlace) -> String? {
        let label = workTitle(p.at)
        return workPlaces.count > 1 && label != title(p) ? label : nil
    }

    func openThreads(in p: ProjectPlace) -> [WorkThread] {
        urgentFirst(openThreads(in: p.at).filter { $0.project == p.project })
    }

    func doneThreads(in p: ProjectPlace) -> [WorkThread] {
        guard let c = connections[p.at.host] else { return [] }
        return c.threads.filter { $0.isDone && $0.workspace == p.at.workspace && $0.project == p.project }.map { qualified($0, c) }
    }

    /// Tasks the tab cannot show in a Thread: an older host has none, and a Thread may lack a Workspace.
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
        let ids = openTasks(of: thread)
        let states = focusTasks.filter { ids.contains($0.id) }.map(taskState)
        if !items(of: thread).isEmpty || thread.plan?.answer != nil || states.contains(.needsYou) { return .needsYou }
        if states.contains(.working) { return .working }
        return !states.isEmpty && states.allSatisfy { $0 == .paused } ? .paused : .idle
    }

    /// Why the Thread waits for the user, in words.
    func waitReason(_ thread: WorkThread) -> String {
        let kinds = Set(items(of: thread).map(\.kind))
        if kinds.contains(.failed) { return "Something failed" }
        if thread.plan?.isProposed == true { return "A plan waits for your approval" }
        let ids = openTasks(of: thread)
        let asks = focusTasks.contains { ids.contains($0.id) && taskState($0) == .needsYou }
        if asks || kinds.contains(.decide) || kinds.contains(.reply) || thread.plan?.answer != nil { return "Asks you a question" }
        return kinds.contains(.review) ? "Ready for your review" : "Needs you"
    }

    /// What the user can act on in the Thread; empty exactly when `workState` is not `.needsYou`.
    func waits(of thread: WorkThread) -> ThreadWaits {
        guard !thread.isDone else { return ThreadWaits() }
        let items = items(of: thread)
        let asked = Set(items.filter(\.isWaiting).compactMap(\.terminal))
        let ids = openTasks(of: thread)
        let agents = focusTasks.filter { ids.contains($0.id) && !asked.contains($0.id) && taskState($0) == .needsYou }
        let plan = thread.plan?.answer != nil && !items.contains { planToAnswer($0)?.id == thread.id }
        return ThreadWaits(items: items, agents: agents, plan: plan)
    }

    private func openTasks(of thread: WorkThread) -> Set<String> {
        Set(thread.tasks.filter { !$0.isClosed }.map(\.terminal))
    }

    private func items(of thread: WorkThread) -> [InboxItem] {
        let ids = openTasks(of: thread)
        return inbox.items.filter { i in i.thread == thread.id || i.terminal.map(ids.contains) == true }
    }

    /// The order inside each state is kept: the newest first.
    private func urgentFirst(_ threads: [WorkThread]) -> [WorkThread] {
        let states = Dictionary(threads.map { ($0.id, workState($0)) }) { a, _ in a }
        return [TaskState.needsYou, .working, .idle, .paused].flatMap { s in threads.filter { states[$0.id] == s } }
    }
}
