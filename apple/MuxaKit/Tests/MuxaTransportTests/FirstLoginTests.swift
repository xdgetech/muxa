import Foundation
import NIOCore
import NIOPosix
import Testing

@testable import MuxaTransport

struct FirstLoginTests {
    @Test func theProbeOutputGivesThePathAndTheReport() throws {
        let found = try FirstLogin.parse(Data("Welcome!\nmuxa-bridge=/opt/homebrew/bin/muxa-bridge\n{\"checks\":[]}\n".utf8))
        #expect(found.bridge == "/opt/homebrew/bin/muxa-bridge")
        #expect(String(decoding: found.report, as: UTF8.self) == "{\"checks\":[]}\n")
        #expect(try FirstLogin.parse(Data("muxa-bridge=\n".utf8)) == FirstLogin.Probe(bridge: nil))
        #expect(throws: TransportError.self) { try FirstLogin.parse(Data("sh: syntax error\n".utf8)) }
    }

    @Test func onlyAPlainAbsolutePathGoesIntoTheKey() {
        #expect(FirstLogin.isPlainPath("/Users/me/.local/bin/muxa-bridge"))
        #expect(FirstLogin.isPlainPath("/opt/homebrew/bin/muxa-bridge"))
        #expect(!FirstLogin.isPlainPath("~/.local/bin/muxa-bridge"))
        #expect(!FirstLogin.isPlainPath("/Users/my name/bin/muxa-bridge"))
        #expect(!FirstLogin.isPlainPath("/x/$(id)/muxa-bridge"))
        #expect(!FirstLogin.isPlainPath("/x/müxa"))
    }

    // Citadel's `CommandFailed` has no public init; exit 127 is checked against sshd by hand.
    @Test func aRefusedPortIsNamedAndOtherExitsStayAsTheyAre() {
        #expect(TransportError.classify(exit: OtherError()) is OtherError)
        let refused = IOError(errnoCode: ECONNREFUSED, reason: "connect")
        #expect(TransportError.isRefused(refused))
        #expect(!TransportError.isRefused(IOError(errnoCode: ETIMEDOUT, reason: "connect")))
        #expect(TransportError.classify(refused, rejected: nil, host: "mini") == .sshRefused)
    }

    #if os(macOS)
    /// Runs the probe as sshd would, in a fresh HOME whose login shell adds `bin`.
    private func probe(home: URL, shell: URL) throws -> FirstLogin.Probe {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", FirstLogin.probeScript]
        p.environment = ["HOME": home.path, "PATH": "/usr/bin:/bin", "SHELL": shell.path]
        let out = Pipe()
        p.standardOutput = out
        try p.run()
        p.waitUntilExit()
        #expect(p.terminationStatus == 0)
        return try FirstLogin.parse(out.fileHandleForReading.readDataToEndOfFile())
    }

    private func write(_ text: String, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
    }

    @Test func theProbeFindsTheBridgeOnTheLoginPathAndRunsTheDoctor() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("muxa-probe-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: home) }
        let bin = home.appendingPathComponent("tools")
        // A login shell that prints a banner, adds `tools` to PATH, then runs the command.
        let shell = home.appendingPathComponent("login-sh")
        try write("#!/bin/sh\necho 'Last login: today'\nPATH=\(bin.path):$PATH; export PATH\nshift; eval \"$1\"\n", to: shell)

        #expect(try probe(home: home, shell: shell) == FirstLogin.Probe(bridge: nil))

        try write("#!/bin/sh\n[ \"$1 $2\" = 'doctor --json' ] && command -v hc && echo '{\"checks\":[]}'\n",
                  to: bin.appendingPathComponent("muxa-bridge"))
        try write("#!/bin/sh\n", to: bin.appendingPathComponent("hc"))
        let found = try probe(home: home, shell: shell)
        #expect(found.bridge == bin.appendingPathComponent("muxa-bridge").path)
        #expect(String(decoding: found.report, as: UTF8.self)
                == bin.appendingPathComponent("hc").path + "\n{\"checks\":[]}\n",
                "the doctor sees the login PATH")
    }

    @Test func theProbeFallsBackToTheUsualFolders() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("muxa-probe-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: home) }
        let bridge = home.appendingPathComponent(".local/bin/muxa-bridge")
        try write("#!/bin/sh\n", to: bridge)
        let found = try probe(home: home, shell: URL(fileURLWithPath: "/nonexistent/sh"))
        #expect(found.bridge == bridge.path)
    }
    #endif
}

private struct OtherError: Error {}
