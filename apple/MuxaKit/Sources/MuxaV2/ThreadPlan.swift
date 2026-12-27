import Foundation

/// The Workspace Bot's plan for a Thread (ADR 0125). States are the host's
/// words: one a newer host added must not lose the Thread.
public struct ThreadPlan: Codable, Equatable, Sendable {
    /// `proposed`, `active`, `asking`, `stopped` or `done`.
    public var state: String
    /// The approval names the plan the user saw.
    public var revision: Int
    public var summary: String?
    public var steps: [PlanStep]
    /// Why it asks or stopped.
    public var why: String?
    public var report: String?

    public var isProposed: Bool { state == "proposed" }
    public var isAsking: Bool { state == "asking" }
    /// The host starts or may start steps of it.
    public var isOpen: Bool { ["proposed", "active", "asking"].contains(state) }

    public init(state: String, revision: Int, summary: String? = nil, steps: [PlanStep], why: String? = nil, report: String? = nil) {
        self.state = state
        self.revision = revision
        self.summary = summary
        self.steps = steps
        self.why = why
        self.report = report
    }
}

public struct PlanStep: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var title: String
    public var goal: String
    public var place: PlanPlace
    /// The steps that must be accepted first.
    public var after: [String]?
    /// Files of the Bot that go to the step's Task (ADR 0134).
    public var images: [String]?
    /// The agent it starts on; nil: the Thread's, else the Workspace's (ADR 0135).
    public var agent: String?
    /// `waiting`, `working`, `review`, `failed`, `user` or `accepted`.
    public var state: String
    /// The step's Task; a restart changes it.
    public var terminal: String?
    public var report: StepReport?
    /// Why the Bot accepted it.
    public var accepted: String?

    public init(id: String, title: String, goal: String, place: PlanPlace, after: [String]? = nil, agent: String? = nil, state: String = "waiting") {
        self.id = id
        self.title = title
        self.goal = goal
        self.place = place
        self.after = after
        self.agent = agent
        self.state = state
    }
}

/// Where a step works: `branch`, `read` or `all-read`.
public struct PlanPlace: Codable, Equatable, Sendable {
    public var kind: String
    public var repo: String?
    public var branch: String?
    public var base: String?

    public init(kind: String, repo: String? = nil, branch: String? = nil, base: String? = nil) {
        self.kind = kind
        self.repo = repo
        self.branch = branch
        self.base = base
    }
}

/// The Task's review, or why the step failed.
public struct StepReport: Codable, Equatable, Sendable {
    public var note: String
}
