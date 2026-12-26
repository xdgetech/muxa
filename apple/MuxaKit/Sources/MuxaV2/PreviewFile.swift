/// A file of a Task to read from its Inbox item (ADR 0122).
public struct PreviewFile: Equatable, Sendable, Identifiable {
    public var kind: ReaderKind
    public var scope: DiffScope
    public var entry: ReaderEntry

    public var id: String { "\(kind.rawValue)/\(scope.rawValue)/\(entry.path)" }

    /// The files the agent named, in its order, then the changes not named:
    /// uncommitted first, then the branch's. Outside a repo there are no
    /// changes, so its documents and images follow. A named file the Reader
    /// does not list is left out.
    public static func pick(named: [String], docs: ReaderList?, changes: ReaderList?, images: ReaderList?) -> [PreviewFile] {
        func all(_ kind: ReaderKind, _ entries: [ReaderEntry]?, _ scope: DiffScope = .uncommitted) -> [PreviewFile] {
            (entries ?? []).map { PreviewFile(kind: kind, scope: scope, entry: $0) }
        }
        let read = all(.docs, docs?.entries.filter { !$0.path.hasPrefix(".muxa/") }) + all(.images, images?.entries)
        let changed = all(.changes, changes?.entries) + all(.changes, changes?.branch?.entries, .branch)
        // A named document or image shows itself, not its diff.
        let first = named.compactMap { path in (read + changed).first { $0.entry.path == path } }
        var seen: Set<String> = []
        return (first + (docs?.root == nil ? read : changed)).filter { seen.insert($0.entry.path).inserted }
    }
}
