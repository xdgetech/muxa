import Foundation

/// What a Workspace's built-in Bot did last (ADR 0124).
public struct WorkspaceBot: Codable, Equatable, Sendable {
    /// Its `muxa.bot`; no Bot of the user can have this name.
    public static let name = "@workspace"

    public var workspace: String
    /// The oldest first.
    public var actions: [WorkspaceBotAction]
    /// Where the user's messages stand, one for each place; nil on a host before ADR 0141.
    public var talks: [BotTalk]?

    public init(workspace: String, actions: [WorkspaceBotAction] = [], talks: [BotTalk]? = nil) {
        self.workspace = workspace
        self.actions = actions
        self.talks = talks
    }
}

/// The user's last messages to a Workspace Bot from one place (ADR 0141): a
/// Thread, a Project, or the Workspace when it names neither.
public struct BotTalk: Codable, Equatable, Sendable {
    /// The most urgent first.
    public enum State: String, CaseIterable, Sendable {
        /// The Bot asks the user something.
        case waiting
        case working
        /// The Bot works on something else first.
        case queued
        /// It answered, and the user has not seen it.
        case unread
    }

    public var project: String?
    public var thread: String?
    /// A `State`, or one a newer host added.
    public var state: String

    public init(project: String? = nil, thread: String? = nil, state: String) {
        self.project = project
        self.thread = thread
        self.state = state
    }

    public var known: State? { State(rawValue: state) }
}

extension Sequence<BotTalk.State> {
    /// What a row that stands for several places shows.
    public var mostUrgent: BotTalk.State? {
        let all = Array(self)
        return BotTalk.State.allCases.first(where: all.contains)
    }
}

/// Which part of a Workspace Bot's work a page is about.
public enum BotScope: Hashable, Sendable {
    /// The whole Workspace.
    case workspace
    /// One Project's Threads; nil: the ones without a Project.
    case project(String?)
    case thread(String)
}

extension [WorkspaceBotAction] {
    /// The newest `count` actions of the scope, the newest first. An action belongs to its Thread's
    /// Project of now, as `threads` say. One whose place nobody knows is only in the whole Workspace's.
    public func newest(_ count: Int, in scope: BotScope, threads: [WorkThread]) -> [WorkspaceBotAction] {
        let own = filter { action in
            switch scope {
            case .workspace: return true
            case let .thread(id): return action.thread == id
            case let .project(name):
                if let thread = threads.first(where: { $0.id == action.thread }) { return thread.project == name }
                return action.project != nil && action.project == name
            }
        }
        return Array(own.reversed().prefix(count))
    }
}

public struct WorkspaceBotAction: Codable, Equatable, Sendable {
    /// Unix seconds.
    public var at: Int64
    /// `start-task`, `reply`, or one a newer host added.
    public var kind: String
    /// The Task's title.
    public var title: String
    public var thread: String?
    /// Only without a `thread`: the Project the user wrote in (ADR 0141).
    public var project: String?
    /// The Task's agent.
    public var terminal: String?
    /// Why the host refused it.
    public var error: String?

    public init(at: Int64, kind: String, title: String, thread: String? = nil, project: String? = nil,
                terminal: String? = nil, error: String? = nil) {
        self.at = at
        self.kind = kind
        self.title = title
        self.thread = thread
        self.project = project
        self.terminal = terminal
        self.error = error
    }
}

extension Terminal {
    /// The agent of the Workspace Bot's talk.
    public var isWorkspaceBot: Bool { isTaskAgent && bot == WorkspaceBot.name }
}
