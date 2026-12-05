import Foundation

/// What the host still needs before its first Task (ADR 0111), from `hostCheck()`.
public struct HostCheck: Codable, Equatable, Sendable {
    public var checks: [HostCheckItem]
    /// Folders under the host's home that hold git repos, for a first Workspace.
    public var suggestedRoots: [SuggestedRoot]

    public init(checks: [HostCheckItem], suggestedRoots: [SuggestedRoot] = []) {
        self.checks = checks
        self.suggestedRoots = suggestedRoots
    }

    /// `muxa-bridge doctor --json`; nil when it is not a host check (an older bridge).
    public static func decode(_ data: Data) -> HostCheck? {
        try? Coding.decoder.decode(HostCheck.self, from: data)
    }

    /// The checks that need the user: every one that is not `ok`.
    public var open: [HostCheckItem] { checks.filter { $0.state != .ok } }

    /// Get started's first step: the open checks but the agents and the
    /// Workspaces, which have steps of their own.
    public var setup: [HostCheckItem] {
        open.filter { !["claude", "codex", "workspaces"].contains($0.id) }
    }

    /// Claude Code and Codex as the check reports them, in that order.
    public var agents: [AgentCheck] {
        AgentKind.allCases.compactMap { kind in
            checks.first { $0.id == kind.checkID }.map { AgentCheck(kind: kind, item: $0) }
        }
    }
}

/// An agent a Workspace can run (ADR 0111): its command, and the login muxa
/// names for it as a subscription (ADR 0103).
public enum AgentKind: String, CaseIterable, Sendable, Identifiable {
    case claude = "claude-code"
    case codex

    public var id: String { rawValue }
    public var other: AgentKind { self == .claude ? .codex : .claude }
    public var name: String { self == .claude ? "Claude Code" : "Codex" }
    /// The Workspace's agent command.
    public var command: String { self == .claude ? "claude" : "codex" }
    /// The agent's default login folder.
    public var home: String { self == .claude ? "~/.claude" : "~/.codex" }
    var checkID: String { command }

    /// The kind a Workspace's agent command runs: its program's name.
    public static func of(command: String?) -> AgentKind? {
        guard let first = command?.split(separator: " ").first else { return nil }
        return allCases.first { $0.command == first.split(separator: "/").last.map(String.init) }
    }
}

/// One agent in Get started.
public struct AgentCheck: Equatable, Sendable, Identifiable {
    public enum State: Equatable, Sendable {
        /// Installed and a login exists.
        case ready
        /// Installed; the user logs in once in a login terminal.
        case loggedOut
        /// Not installed; `fix.command` installs it.
        case missing
    }

    public var kind: AgentKind
    public var item: HostCheckItem
    public var id: String { kind.id }

    /// The host reports `ok` for a ready agent, and an install command only
    /// for a missing one (`docs/protocol` `HostCheck`).
    public var state: State {
        if item.state == .ok { return .ready }
        return item.fix?.command == nil ? .loggedOut : .missing
    }
}

public struct HostCheckItem: Codable, Equatable, Sendable, Identifiable {
    /// `daemon`, `hc`, `git`, `claude`, `codex`, `workspace-root:<name>`… A
    /// client shows an id it does not know by its title.
    public var id: String
    public var state: CheckState
    public var title: String
    public var detail: String?
    public var fix: CheckFix?

    public init(id: String, state: CheckState, title: String, detail: String? = nil, fix: CheckFix? = nil) {
        self.id = id
        self.state = state
        self.title = title
        self.detail = detail
        self.fix = fix
    }
}

public enum CheckState: String, Codable, Equatable, Sendable {
    case ok, warn, fail
}

public struct CheckFix: Codable, Equatable, Sendable {
    public var text: String
    /// For the user to copy and run on the host; the app never runs it.
    public var command: String?

    public init(text: String, command: String? = nil) {
        self.text = text
        self.command = command
    }
}

public struct SuggestedRoot: Codable, Equatable, Sendable, Identifiable {
    /// As typed: `~/Projects`.
    public var path: String
    public var repos: UInt32

    public init(path: String, repos: UInt32) {
        self.path = path
        self.repos = repos
    }

    public var id: String { path }
}
