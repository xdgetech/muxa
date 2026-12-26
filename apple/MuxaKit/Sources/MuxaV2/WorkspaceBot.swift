import Foundation

/// What a Workspace's built-in Bot did last (ADR 0124).
public struct WorkspaceBot: Codable, Equatable, Sendable {
    /// Its `muxa.bot`; no Bot of the user can have this name.
    public static let name = "@workspace"

    public var workspace: String
    /// The oldest first.
    public var actions: [WorkspaceBotAction]

    public init(workspace: String, actions: [WorkspaceBotAction] = []) {
        self.workspace = workspace
        self.actions = actions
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
    /// The Task's agent.
    public var terminal: String?
    /// Why the host refused it.
    public var error: String?

    public init(at: Int64, kind: String, title: String, thread: String? = nil, terminal: String? = nil, error: String? = nil) {
        self.at = at
        self.kind = kind
        self.title = title
        self.thread = thread
        self.terminal = terminal
        self.error = error
    }
}

extension Terminal {
    /// The agent of the Workspace Bot's talk.
    public var isWorkspaceBot: Bool { isTaskAgent && bot == WorkspaceBot.name }
}
