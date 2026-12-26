import Foundation

/// A Project (ADR 0126): it groups Threads of one Workspace and keeps its own memory.
public struct ProjectSpec: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var name: String
    public var description: String?
    /// As `startTask` names them; a repo is in one Project at most.
    public var repos: [String]

    public var id: String { name }

    public init(name: String, description: String? = nil, repos: [String] = []) {
        self.name = name
        self.description = description
        self.repos = repos
    }

    enum CodingKeys: String, CodingKey { case name, description, repos }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        description = try c.decodeIfPresent(String.self, forKey: .description)
        repos = try c.decode(.repos, or: [])
    }
}
