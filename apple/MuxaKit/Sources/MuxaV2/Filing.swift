import Foundation

/// Where a message without a place went, or may go (ADR 0128).
public struct FilingPlace: Codable, Equatable, Hashable, Sendable {
    public var workspace: String
    public var project: String?

    public init(workspace: String, project: String? = nil) {
        self.workspace = workspace
        self.project = project
    }
}

/// A message the user wrote without a place (ADR 0128).
public struct Filing: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    /// Unix seconds.
    public var at: Int64
    /// `finding`, `choose`, `sent`, or one a newer host added.
    public var state: String
    public var text: String
    /// The images that go with it (ADR 0134).
    public var images: [String]?
    public var place: FilingPlace?
    /// The Workspace Bot's agent that got it.
    public var terminal: String?
    /// Up to 3 likely places; empty in `choose` means any place.
    public var choices: [FilingPlace]
    /// Why it was not sent.
    public var error: String?

    public var isSent: Bool { state == "sent" }
    /// The host still looks; the user can pick meanwhile.
    public var isFinding: Bool { state == "finding" }

    public init(id: String, at: Int64, state: String, text: String, images: [String]? = nil, place: FilingPlace? = nil,
                terminal: String? = nil, choices: [FilingPlace] = [], error: String? = nil) {
        self.id = id
        self.at = at
        self.state = state
        self.text = text
        self.images = images
        self.place = place
        self.terminal = terminal
        self.choices = choices
        self.error = error
    }

    enum CodingKeys: String, CodingKey { case id, at, state, text, images, place, terminal, choices, error }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        at = try c.decode(Int64.self, forKey: .at)
        state = try c.decode(String.self, forKey: .state)
        text = try c.decode(String.self, forKey: .text)
        images = try c.decodeIfPresent([String].self, forKey: .images)
        place = try c.decodeIfPresent(FilingPlace.self, forKey: .place)
        terminal = try c.decodeIfPresent(String.self, forKey: .terminal)
        choices = try c.decodeIfPresent([FilingPlace].self, forKey: .choices) ?? []
        error = try c.decodeIfPresent(String.self, forKey: .error)
    }
}

extension ChatEntry {
    /// What the agent last said to the user's message `text`, before the next
    /// one; nil while it said nothing. The message that starts an agent is in
    /// its files, not in its conversation, so there the first turn answers it.
    public static func answer(to text: String, in entries: [ChatEntry]) -> String? {
        let asked = entries.indices.filter { entries[$0].kind == "user" }
        let own = asked.last { entries[$0].text?.contains(text) == true }
        guard let from = own ?? (asked.count == 1 ? asked.first : nil) else { return nil }
        let turn = entries[(from + 1)...].prefix { $0.kind != "user" }
        return turn.last { $0.kind == "assistant" && $0.text?.isEmpty == false }?.text
    }
}
