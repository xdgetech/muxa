import CryptoKit
import Foundation
import Testing

@testable import MuxaV2

/// Download All (ADR 0139). The names are the cases of `Fixtures/output-zip.json`, which Kotlin tests too.
struct OutputZipTests {
    struct Case: Decodable {
        var title: String
        var tasks: [ThreadTask]
        var outputs: [TaskOutputs]
        var name: String
        var inside: [String]
        var refused: [String]
    }

    struct Gone: LocalizedError {
        var errorDescription: String? { "no longer on the host" }
    }

    @Test func eachFileGetsASafePathOfItsOwn() throws {
        struct Fixture: Decodable { var cases: [Case] }
        let url = try #require(Bundle.module.url(forResource: "output-zip", withExtension: "json", subdirectory: "Fixtures"))
        let cases = try JSONDecoder().decode(Fixture.self, from: Data(contentsOf: url)).cases
        #expect(cases.count == 4)
        for c in cases {
            let zip = OutputZip(title: c.title, tasks: c.tasks, outputs: c.outputs)
            // By bytes: a String equals its other Unicode form.
            #expect(Data(zip.name.utf8) == Data(c.name.utf8), "\(zip.name)")
            #expect(zip.entries.map { Data($0.inside.utf8) } == c.inside.map { Data($0.utf8) }, "\(zip.entries.map(\.inside))")
            #expect(zip.refused.map(\.path) == c.refused)
        }
    }

    /// Unpacked by the system's own tool, every file has the bytes of its
    /// source, and the page's relative image path leads to the image.
    @Test func theUnpackedFilesAreTheFilesOfTheHost() async throws {
        try await inFolder { folder in
            let png = Data((0..<300_000).map { UInt8(truncatingIfNeeded: $0 &* 31 ^ $0 >> 7) })
            let files: [String: (ReaderContent, Data)] = [
                "docs/page.html": Self.text("<img src=\"shots/a.png\">\r\n"),
                "docs/shots/a.png": (ReaderContent(path: "", data: png.base64EncodedString(), mtime: 1_798_000_000), png),
                "メモ.md": Self.text("\u{FEFF}# 日本語 か\u{3099}\n"),
                "empty.md": Self.text(""),
                "sjis.html": (ReaderContent(path: "", text: "\u{FFFD}", data: "k/o="), Data([0x93, 0xFA])),
            ]
            let zip = Self.zip(files.keys.sorted())
            let file = folder.appendingPathComponent("out.zip")
            let written = try await zip.write(to: file) { try #require(files[$0.path]).0 }
            #expect(written == .init(saved: 5, missing: []))

            let out = folder.appendingPathComponent("unpacked")
            try Self.run("/usr/bin/ditto", "-x", "-k", file.path, out.path)
            try Self.run("/usr/bin/unzip", "-tq", file.path)
            for (path, (_, bytes)) in files {
                let saved = try Data(contentsOf: out.appendingPathComponent("QA/\(path)"))
                #expect(SHA256.hash(data: saved) == SHA256.hash(data: bytes), "\(path)")
            }
            let page = out.appendingPathComponent("QA/docs/page.html")
            let image = try #require(URL(string: "shots/a.png", relativeTo: page))
            let seen = try Data(contentsOf: image)
            #expect(seen == png)
        }
    }

    @Test func aFileThatCannotBeReadIsNamedAndTheOthersAreSaved() async throws {
        try await inFolder { folder in
            let zip = Self.zip(["a.md", "gone.png", "tool.bin", "../b.md", "c.md"])
            let file = folder.appendingPathComponent("out.zip")
            let steps = Steps()
            let written = try await zip.write(to: file, read: { entry in
                if entry.path == "gone.png" { throw Gone() }
                // As a host before ADR 0139 answers.
                if entry.path == "tool.bin" { return ReaderContent(path: entry.path, binary: true) }
                return ReaderContent(path: entry.path, text: entry.path)
            }, progress: { await steps.add($0) })
            #expect(written.saved == 2)
            #expect(written.missing.map(\.path) == ["../b.md", "gone.png", "tool.bin"])
            #expect(written.missing[1].reason == "no longer on the host")
            #expect(await steps.all == [0, 1, 2, 3])
            let out = folder.appendingPathComponent("unpacked")
            try Self.run("/usr/bin/ditto", "-x", "-k", file.path, out.path)
            #expect(try Self.names(in: out.appendingPathComponent("QA")) == ["a.md", "c.md"])
        }
    }

    @Test func nothingReadLeavesNoZip() async throws {
        try await inFolder { folder in
            let written = try await Self.zip(["a.md"]).write(to: folder.appendingPathComponent("out.zip")) { _ in throw Gone() }
            #expect(written.saved == 0 && written.missing.map(\.path) == ["a.md"])
            #expect(try Self.names(in: folder).isEmpty)
        }
    }

    /// Also when the read under way fails because of it.
    @Test(arguments: [true, false])
    func aStoppedDownloadLeavesNoFile(readFails: Bool) async throws {
        try await inFolder { folder in
            let file = folder.appendingPathComponent("out.zip")
            let zip = Self.zip(["a.md", "b.md", "c.md"])
            let steps = Steps()
            let work = Task {
                try await zip.write(to: file) { entry in
                    await steps.add(1)
                    if entry.path == "b.md" {
                        withUnsafeCurrentTask { $0?.cancel() }
                        if readFails { throw Gone() }
                    }
                    return ReaderContent(path: entry.path, text: "x")
                }
            }
            await #expect(throws: CancellationError.self) { try await work.value }
            #expect(await steps.all.count == 2, "the third file is not asked for")
            let left = try Self.names(in: folder)
            #expect(left.isEmpty)
        }
    }

    /// From the demo, as the app does it, after the Task closed.
    @Test(.timeLimit(.minutes(1)))
    func aThreadsOutputsAreSavedAfterItsTaskClosed() async throws {
        let c = try await V2Client.open(DemoChannel(), name: "test")
        _ = try await c.inbox(.inboxApprove(item: "d1", worktree: nil))
        let record = try await c.thread("th1")
        let zip = OutputZip(title: record.thread.title, tasks: record.thread.tasks, outputs: record.newestOutputs)
        #expect(zip.name == "fix-login.zip")
        #expect(zip.entries.map(\.inside) == ["fix-login/PLAN.md", "fix-login/screenshots/login.png", "fix-login/design/login.html", "fix-login/test-results.txt"])
        try await inFolder { folder in
            let written = try await zip.write(to: folder.appendingPathComponent(zip.name)) {
                try await c.threadOutput("th1", terminal: $0.terminal, path: $0.path)
            }
            #expect(written == .init(saved: 4, missing: []))
        }
    }

    private actor Steps {
        var all: [Int] = []
        func add(_ n: Int) { all.append(n) }
    }

    private static func zip(_ files: [String]) -> OutputZip {
        let task = ThreadTask(terminal: "t1", title: "QA")
        return OutputZip(title: "Login", tasks: [task], outputs: [TaskOutputs(terminal: "t1", at: 1, files: files)])
    }

    private static func names(in folder: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
    }

    private static func text(_ s: String) -> (ReaderContent, Data) {
        (ReaderContent(path: "", text: s, mtime: 1_798_000_000), Data(s.utf8))
    }

    private static func run(_ tool: String, _ arguments: String...) throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = arguments
        p.standardOutput = FileHandle.nullDevice
        try p.run()
        p.waitUntilExit()
        #expect(p.terminationStatus == 0, "\(tool)")
    }

    private func inFolder(_ body: (URL) async throws -> Void) async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try await body(folder)
    }
}
