import Foundation

/// All files of a Thread's outputs as one zip (ADR 0139): a folder for each
/// Task, with the files' own paths in it, so a page still finds its images.
public struct OutputZip: Equatable, Sendable {
    public struct Entry: Equatable, Sendable {
        public var terminal: String
        /// As the review names it.
        public var path: String
        /// Its path in the zip.
        public var inside: String
    }

    /// A file that is not in the zip.
    public struct Missing: Equatable, Sendable {
        public var path: String
        public var reason: String
    }

    public struct Written: Equatable, Sendable {
        /// 0: no zip was written.
        public var saved: Int
        public var missing: [Missing]
    }

    /// The zip's file name, from the Thread's title.
    public let name: String
    public let entries: [Entry]
    /// Files whose path could leave the folder where the zip unpacks.
    public let refused: [Missing]

    public init(title: String, tasks: [ThreadTask], outputs: [TaskOutputs]) {
        name = Self.fileName(title, or: "Outputs") + ".zip"
        var entries: [Entry] = [], refused: [Missing] = []
        var folders: Set<String> = []
        for o in outputs {
            guard let files = o.files, !files.isEmpty else { continue }
            let task = tasks.first { $0.terminal == o.terminal }?.title ?? ""
            let folder = Self.free(Self.fileName(task, or: "Task"), in: &folders)
            var paths: Set<Data> = [], names: Set<String> = []
            for file in files {
                guard let path = Self.plain(file) else {
                    refused.append(Missing(path: file, reason: "Its path is not safe in a ZIP."))
                    continue
                }
                // `./a.md` and `a.md` are one file. Two Unicode forms of a name are not.
                guard paths.insert(Data(path.utf8)).inserted else { continue }
                entries.append(Entry(terminal: o.terminal, path: file, inside: folder + "/" + Self.free(path, in: &names)))
            }
        }
        self.entries = entries
        self.refused = refused
    }

    /// Reads the files one by one into a zip at `file`. A file that cannot be
    /// read is in `missing`, and the others are saved. It throws when the disk
    /// fails or the caller's task is cancelled, and then leaves no file.
    public func write(
        to file: URL,
        read: @Sendable (Entry) async throws -> ReaderContent,
        progress: @Sendable (Int) async -> Void = { _ in }
    ) async throws -> Written {
        var missing = refused
        var saved = 0
        do {
            try Data().write(to: file)
            let out = try FileHandle(forWritingTo: file)
            defer { try? out.close() }
            var zip = StoredZip()
            for (n, entry) in entries.enumerated() {
                try Task.checkCancellation()
                await progress(n)
                let content: ReaderContent
                do {
                    content = try await read(entry)
                } catch {
                    try Task.checkCancellation()
                    missing.append(Missing(path: entry.path, reason: error.localizedDescription))
                    continue
                }
                try Task.checkCancellation()
                guard let data = content.fileBytes else {
                    missing.append(Missing(path: entry.path, reason: "The host did not send this binary file. Update muxa on the host."))
                    continue
                }
                guard zip.fits(data) else {
                    missing.append(Missing(path: entry.path, reason: "The ZIP is full."))
                    continue
                }
                let modified = content.mtime.map { Date(timeIntervalSince1970: TimeInterval($0)) }
                try out.write(contentsOf: zip.header(path: entry.inside, data: data, modified: modified))
                try out.write(contentsOf: data)
                saved += 1
            }
            try out.write(contentsOf: zip.end())
        } catch {
            try? FileManager.default.removeItem(at: file)
            throw error
        }
        if saved == 0 { try? FileManager.default.removeItem(at: file) }
        return Written(saved: saved, missing: missing)
    }

    /// The path without `.` parts; nil when it is absolute, goes up, or a
    /// system could read it in another way. By bytes: as a `Character`, a `/`
    /// with a combining mark is not a `/`.
    static func plain(_ path: String) -> String? {
        let odd = path.unicodeScalars.contains { $0 == "\\" || $0.properties.generalCategory == .control }
        guard !odd, path.utf8.first != UInt8(ascii: "/") else { return nil }
        let parts = path.utf8.split(separator: UInt8(ascii: "/")).map { String(Substring($0)) }.filter { $0 != "." }
        return parts.isEmpty || parts.contains("..") ? nil : parts.joined(separator: "/")
    }

    /// A title as a file name that every system takes.
    static func fileName(_ title: String, or fallback: String) -> String {
        var scalars = String.UnicodeScalarView()
        for c in title.unicodeScalars {
            let control = c.properties.generalCategory == .control
            scalars.append(control ? " " : #"/\:*?"<>|"#.unicodeScalars.contains(c) ? "-" : c)
        }
        var text = String(scalars).split(separator: " ").joined(separator: " ")
        // A file system takes 255 bytes; this leaves room for a number and `.zip`.
        while text.utf8.count > 200 { text.removeLast() }
        // A leading dot hides the file, and Windows drops a trailing one.
        text = text.trimmingCharacters(in: CharacterSet(charactersIn: " ."))
        return text.isEmpty ? fallback : text
    }

    /// `path`, or `a 2.png` when `used` has it. macOS and Windows see `A.png`
    /// and `a.png` as one file.
    private static func free(_ path: String, in used: inout Set<String>) -> String {
        let scalars = path.unicodeScalars
        let start = scalars.lastIndex(of: "/").map { scalars.index(after: $0) } ?? scalars.startIndex
        let dot = scalars[start...].dropFirst().lastIndex(of: ".") ?? scalars.endIndex
        var name = path, n = 2
        while !used.insert(name.precomposedStringWithCanonicalMapping.lowercased()).inserted {
            name = "\(path[..<dot]) \(n)\(path[dot...])"
            n += 1
        }
        return name
    }
}
