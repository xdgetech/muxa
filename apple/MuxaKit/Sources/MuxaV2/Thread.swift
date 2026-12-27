import Foundation

/// The user's piece of work (ADR 0123): one or more Tasks.
public struct WorkThread: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var workspace: String?
    /// The Workspace's Project it belongs to (ADR 0126).
    public var project: String?
    public var title: String
    /// Unix seconds.
    public var created: Int64
    public var done: Bool?
    /// The oldest first.
    public var tasks: [ThreadTask]
    /// The steps the Workspace Bot proposed (ADR 0125).
    public var plan: ThreadPlan?
    /// The agent the user picked when it began: its next Tasks start on it (ADR 0137).
    public var agent: String?

    public var isDone: Bool { done == true }

    public init(id: String, workspace: String?, title: String, created: Int64, done: Bool? = nil, tasks: [ThreadTask] = [], agent: String? = nil) {
        self.id = id
        self.workspace = workspace
        self.title = title
        self.created = created
        self.done = done
        self.tasks = tasks
        self.agent = agent
    }
}

public struct ThreadTask: Codable, Equatable, Sendable {
    /// The Task's agent; a restart changes it.
    public var terminal: String
    public var title: String
    public var dir: String?
    /// Approved or closed.
    public var closed: Bool?
    /// The Workspace Bot started it (ADR 0124).
    public var byBot: Bool?

    public var isClosed: Bool { closed == true }
}

/// What the user or the work said.
public struct ThreadEntry: Codable, Equatable, Sendable {
    /// Unix seconds.
    public var at: Int64
    /// `task`, `message`, `review`, `reply`, `bot-reply`, `plan`, `accepted`, `approved`, `closed`, or one a newer host added.
    public var kind: String
    public var text: String?
    public var terminal: String?
}

/// A Thread with its log, the oldest entry first.
public struct ThreadRecord: Codable, Equatable, Sendable {
    public var thread: WorkThread
    public var log: [ThreadEntry]
    /// What each Task's last review named; nil from a host before ADR 0132.
    public var outputs: [TaskOutputs]?
}

/// The files and links that the last review of a Task named (ADR 0132).
public struct TaskOutputs: Codable, Equatable, Sendable {
    public var terminal: String
    /// Unix seconds.
    public var at: Int64
    /// Relative to the Task's working place.
    public var files: [String]?
    public var links: [ItemLink]?

    public init(terminal: String, at: Int64, files: [String]? = nil, links: [ItemLink]? = nil) {
        self.terminal = terminal
        self.at = at
        self.files = files
        self.links = links
    }
}

/// How an output opens.
public enum OutputKind: Sendable {
    case image, html, markdown, text

    public init(path: String) {
        switch path.split(separator: "/").last?.split(separator: ".").last?.lowercased() {
        case "png", "jpg", "jpeg", "gif", "webp": self = .image
        case "html", "htm": self = .html
        case "md", "markdown": self = .markdown
        default: self = .text
        }
    }
}

extension ThreadRecord {
    /// The last words of the work for the user: a report, a question, a failure or an
    /// answer. `terminal` picks those of one Task.
    public func lastWord(of terminal: String? = nil) -> ThreadEntry? {
        log.last { e in
            ["review", "bot-reply", "failed", "asked"].contains(e.kind) && e.text?.isEmpty == false
                && (terminal == nil || e.terminal == terminal)
        }
    }

    /// The outputs, the newest review first.
    public var newestOutputs: [TaskOutputs] {
        (outputs ?? []).enumerated().sorted { ($0.element.at, $0.offset) > ($1.element.at, $1.offset) }.map(\.element)
    }
}
