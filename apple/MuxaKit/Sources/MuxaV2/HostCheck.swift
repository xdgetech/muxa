import Foundation

/// What the host still needs before its first Task (ADR 0109), from `hostCheck()`.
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
