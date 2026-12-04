import Foundation

/// The host's Library (ADR 0112): instructions, rules, skills and memory that
/// every login and both agents get. Absent from an older host.
public struct SettingsLibrary: Codable, Equatable, Sendable {
    /// As written, `~/` included; the default when the file names none.
    public var path: String
    /// The folder exists. Without it the Library is off.
    public var exists: Bool
    /// The daemon syncs memory with the Library's git remote.
    public var remoteSync: Bool
    /// The remote's URL, credentials left out.
    public var remote: String?
    /// When the last sync finished.
    public var lastSync: Date?
    public var ahead: UInt32
    public var behind: UInt32
    /// What to fix: a stopped sync, skills in the old folder, a login skill
    /// that hides a Library skill.
    public var problems: [String]
    /// The user's `INSTRUCTIONS.md`; nil when it cannot be read.
    public var instructions: String?
    public var skills: [LibrarySkill]
    /// Per Workspace with a part in the Library.
    public var workspaces: [LibraryWorkspace]

    /// The most the host takes for one instruction file.
    public static let instructionsLimit = 16 * 1024
    /// Agents read this many lines of `MEMORY.md`.
    public static let memoryLinesRead: UInt32 = 200
    public static let defaultPath = "~/.config/muxa/library"

    public init(path: String = SettingsLibrary.defaultPath, exists: Bool = false, remoteSync: Bool = false,
                remote: String? = nil, lastSync: Date? = nil, ahead: UInt32 = 0, behind: UInt32 = 0,
                problems: [String] = [], instructions: String? = nil, skills: [LibrarySkill] = [],
                workspaces: [LibraryWorkspace] = []) {
        self.path = path
        self.exists = exists
        self.remoteSync = remoteSync
        self.remote = remote
        self.lastSync = lastSync
        self.ahead = ahead
        self.behind = behind
        self.problems = problems
        self.instructions = instructions
        self.skills = skills
        self.workspaces = workspaces
    }

    public func workspace(_ name: String) -> LibraryWorkspace? {
        workspaces.first { $0.workspace == name }
    }

    enum CodingKeys: String, CodingKey {
        case path, exists, remote, ahead, behind, problems, instructions, skills, workspaces
        case remoteSync = "remote_sync"
        case lastSync = "last_sync"
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        path = try c.decode(.path, or: Self.defaultPath)
        exists = try c.decode(.exists, or: false)
        remoteSync = try c.decode(.remoteSync, or: false)
        remote = try c.decodeIfPresent(String.self, forKey: .remote)
        lastSync = try c.decodeIfPresent(UInt64.self, forKey: .lastSync).map { Date(timeIntervalSince1970: TimeInterval($0)) }
        ahead = try c.decode(.ahead, or: 0)
        behind = try c.decode(.behind, or: 0)
        problems = try c.decode(.problems, or: [])
        instructions = try c.decodeIfPresent(String.self, forKey: .instructions)
        skills = try c.decode(.skills, or: [])
        workspaces = try c.decode(.workspaces, or: [])
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(path, forKey: .path)
        try c.encode(exists, forKey: .exists)
        try c.encode(remoteSync, forKey: .remoteSync)
        try c.encodeIfPresent(remote, forKey: .remote)
        try c.encodeIfPresent(lastSync.map { UInt64($0.timeIntervalSince1970) }, forKey: .lastSync)
        try c.encode(ahead, forKey: .ahead)
        try c.encode(behind, forKey: .behind)
        try c.encode(problems, forKey: .problems)
        try c.encode(instructions, forKey: .instructions)
        try c.encode(skills, forKey: .skills)
        try c.encode(workspaces, forKey: .workspaces)
    }
}

/// A skill in the Library. Claude Code always loads it; `codex` says how Codex gets it.
public struct LibrarySkill: Codable, Equatable, Sendable, Identifiable {
    public var name: String
    public var description: String
    /// Nil: the user's, for every Workspace.
    public var workspace: String?
    /// `linked` (in Codex's skill list) or `index` (its instructions name the file).
    public var codex: String

    public var id: String { "\(workspace ?? "")/\(name)" }

    public init(name: String, description: String = "", workspace: String? = nil, codex: String = "linked") {
        self.name = name
        self.description = description
        self.workspace = workspace
        self.codex = codex
    }

    enum CodingKeys: String, CodingKey { case name, description, workspace, codex }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        description = try c.decode(.description, or: "")
        workspace = try c.decodeIfPresent(String.self, forKey: .workspace)
        codex = try c.decode(.codex, or: "linked")
    }
}

/// A Workspace's part of the Library.
public struct LibraryWorkspace: Codable, Equatable, Sendable, Identifiable {
    public var workspace: String
    /// Its `INSTRUCTIONS.md`; nil when it cannot be read.
    public var instructions: String?
    /// Files in its memory folder.
    public var memoryFiles: UInt32
    public var memoryBytes: UInt64
    /// Lines of `MEMORY.md`; agents read the first 200.
    public var memoryLines: UInt32

    public var id: String { workspace }

    public init(workspace: String, instructions: String? = "", memoryFiles: UInt32 = 0, memoryBytes: UInt64 = 0,
                memoryLines: UInt32 = 0) {
        self.workspace = workspace
        self.instructions = instructions
        self.memoryFiles = memoryFiles
        self.memoryBytes = memoryBytes
        self.memoryLines = memoryLines
    }

    enum CodingKeys: String, CodingKey {
        case workspace, instructions
        case memoryFiles = "memory_files"
        case memoryBytes = "memory_bytes"
        case memoryLines = "memory_lines"
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        workspace = try c.decode(String.self, forKey: .workspace)
        instructions = try c.decodeIfPresent(String.self, forKey: .instructions)
        memoryFiles = try c.decode(.memoryFiles, or: 0)
        memoryBytes = try c.decode(.memoryBytes, or: 0)
        memoryLines = try c.decode(.memoryLines, or: 0)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(workspace, forKey: .workspace)
        try c.encode(instructions, forKey: .instructions)
        try c.encode(memoryFiles, forKey: .memoryFiles)
        try c.encode(memoryBytes, forKey: .memoryBytes)
        try c.encode(memoryLines, forKey: .memoryLines)
    }
}

/// Whether a Workspace's Bots start on Codex while Claude is full (ADR 0114). Read only.
public struct BotsOnCodex: Codable, Equatable, Sendable {
    public var runs: Bool
    /// Why they stay on Claude, when `runs` is false.
    public var why: String?
    /// Bot rules that have no Codex form, each with the reason.
    public var notApplied: [String]

    public init(runs: Bool, why: String? = nil, notApplied: [String] = []) {
        self.runs = runs
        self.why = why
        self.notApplied = notApplied
    }

    enum CodingKeys: String, CodingKey {
        case runs, why
        case notApplied = "not_applied"
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        runs = try c.decode(.runs, or: false)
        why = try c.decodeIfPresent(String.self, forKey: .why)
        notApplied = try c.decode(.notApplied, or: [])
    }
}
