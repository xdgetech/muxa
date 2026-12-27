import Foundation
import MuxaV2

/// What opens the Start Task sheet: empty, or prefilled from an Inbox item or a capture.
struct TaskSeed: Identifiable, Equatable {
    let id = UUID()
    var title = ""
    var goal: String?
    var workspace: String?
    /// The host to start it on; nil lets Start Task pick (ADR 0109).
    var host: HostRef?
    /// The Thread the Task joins (ADR 0123), on `host` and in `workspace`.
    var thread: WorkThread?
    /// The Project the user started it from (ADR 0128).
    var project: String?
}

/// One `start-task` request (protocol v2, Task actions).
struct TaskRequest: Equatable {
    var workspace: String
    var title: String
    var goal: String?
    var places: [PlaceSpec]
    var plan: Bool
    var loop: LoopSpec?
    /// A talk with this Bot (ADR 0083).
    var bot: String? = nil
    /// Claude Code runs with Claude in Chrome (ADR 0107).
    var chrome = false
    /// `claude-code` or `codex` (ADR 0135). Nil lets the host pick.
    var agent: String? = nil
    /// The Thread it joins, by its qualified id; nil makes a new one (ADR 0123).
    var thread: String? = nil
    /// The Project of its new Thread; nil: the one of the repo (ADR 0126).
    var project: String? = nil
    /// The host that runs it; nil is the host in scope.
    var host: HostRef? = nil
}

/// The Start Task form's choices for one Workspace: one repo or none (ADR 0077).
struct TaskDraft {
    /// How the Task uses its one repo.
    enum RepoMode: String, CaseIterable, Identifiable {
        case branch = "Branch", read = "Read only"
        var id: Self { self }
    }

    var title: String
    var goal: String
    var workspace = ""
    /// Nil: no repo; the Task's folder, with every repo read only.
    var repo: String?
    /// Nil: the one of the repo.
    var project: String?
    var mode = RepoMode.branch
    var branch = ""
    var plan = false
    var chrome = false
    /// Nil: the Thread's, else the Workspace's with its fallback (ADR 0135).
    var agent: AgentKind?
    var loop = false
    var check = ""
    var attempts = 3

    init(seed: TaskSeed) {
        title = seed.title
        goal = seed.goal ?? ""
    }

    /// A new Workspace: its repos and checks differ.
    mutating func choose(_ ws: Workspace) {
        workspace = ws.name
        repo = nil
        project = nil
        mode = .branch
        branch = ""
        chrome = false
        agent = nil
        loop = false
        if case .list(let checks)? = ws.loop?.checks { check = checks.first ?? "" } else { check = "" }
    }

    /// What still keeps Start off, or nil.
    func missing(in ws: Workspace) -> String? {
        if trimmed(title).isEmpty { return "Name the Task." }
        if let repo, mode == .branch, trimmed(branch).isEmpty { return "Name the branch for \(repo)." }
        if loop, ws.loop?.checks == .any, trimmed(check).isEmpty { return "Type the loop's check." }
        return nil
    }

    /// What the Task starts on before any fallback; nil for a program muxa does not know.
    func kind(in ws: Workspace, thread: WorkThread?) -> AgentKind? {
        agent ?? thread?.agent.flatMap(AgentKind.init(rawValue:)) ?? ws.primary
    }

    func request(in ws: Workspace, thread: WorkThread? = nil) -> TaskRequest {
        let places: [PlaceSpec]
        switch (repo, mode) {
        case (nil, _): places = [.allRead]
        case let (repo?, .branch): places = [.branch(repo: repo, branch: trimmed(branch))]
        case let (repo?, .read): places = [.read(repo: repo)]
        }
        let goal = trimmed(goal)
        return TaskRequest(
            workspace: ws.name, title: trimmed(title), goal: goal.isEmpty ? nil : goal, places: places,
            plan: plan,
            loop: loop && ws.loop != nil
                ? LoopSpec(check: trimmed(check).isEmpty ? nil : trimmed(check), maxAttempts: UInt32(attempts)) : nil,
            chrome: chrome && kind(in: ws, thread: thread) == .claude, agent: agent?.id, thread: thread?.id)
    }

    private func trimmed(_ s: String) -> String { s.trimmingCharacters(in: .whitespacesAndNewlines) }
}
