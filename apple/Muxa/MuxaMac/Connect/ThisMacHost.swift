import Foundation
import MuxaTransport
import Observation
import ServiceManagement

/// Set Up This Mac (ADR 0111): the daemon from the app's `Contents/Helpers`,
/// started at login by the LaunchAgent in `Contents/Library/LaunchAgents`.
@MainActor @Observable
final class ThisMacHost {
    private(set) var state: ThisMac = .noHelpers
    private(set) var working = false
    /// Why the last action failed, for the card.
    private(set) var error: String?

    private let service = SMAppService.agent(plistName: ThisMac.plistName)

    /// How long Set Up waits for the daemon's socket.
    private static let startWait: Duration = .seconds(10)
    private static let poll: Duration = .milliseconds(250)

    private static var bridge: URL {
        Bundle.main.bundleURL.appending(path: "Contents/Helpers/muxa-bridge")
    }

    /// `muxa-bridge daemon install`'s file.
    private static var terminalAgent: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appending(path: "Library/LaunchAgents/\(ThisMac.plistName)")
    }

    func refresh() {
        let files = FileManager.default
        state = ThisMac.state(
            socket: files.fileExists(atPath: UnixSocketBytes.serverSocket.path),
            helpers: files.isExecutableFile(atPath: Self.bridge.path),
            service: Self.status(service.status),
            terminalAgent: files.fileExists(atPath: Self.terminalAgent.path)
        )
    }

    /// Registers the LaunchAgent, after removing the terminal's one when it
    /// exists, and waits for the socket. True when the daemon answers.
    func setUp() async -> Bool {
        working = true
        error = nil
        defer {
            working = false
            refresh()
        }
        do {
            if FileManager.default.fileExists(atPath: Self.terminalAgent.path) {
                try await Self.bridgeCommand(["daemon", "uninstall"])
            }
            try service.register()
        } catch {
            self.error = Self.message(error)
            return false
        }
        if service.status == .requiresApproval {
            SMAppService.openSystemSettingsLoginItems()
            return false
        }
        return await waitForSocket()
    }

    /// Unregisters the LaunchAgent: the daemon stops and does not start at login.
    func turnOff() async {
        working = true
        error = nil
        do {
            try await service.unregister()
        } catch {
            self.error = Self.message(error)
        }
        working = false
        refresh()
    }

    func openLoginItems() {
        SMAppService.openSystemSettingsLoginItems()
    }

    private func waitForSocket() async -> Bool {
        let clock = ContinuousClock()
        let end = clock.now.advanced(by: Self.startWait)
        while clock.now < end {
            if FileManager.default.fileExists(atPath: UnixSocketBytes.serverSocket.path) { return true }
            try? await Task.sleep(for: Self.poll)
        }
        error = "muxa did not start. Check Again in a moment, or Turn Off and set it up again."
        return false
    }

    private static func status(_ s: SMAppService.Status) -> ThisMac.Service {
        switch s {
        case .enabled: .enabled
        case .requiresApproval: .requiresApproval
        case .notFound: .notFound
        case .notRegistered: .notRegistered
        @unknown default: .notRegistered
        }
    }

    private static func message(_ error: any Error) -> String {
        "Set Up did not finish: \(error.localizedDescription)"
    }

    /// Runs the app's `muxa-bridge` and fails with its stderr.
    private static func bridgeCommand(_ arguments: [String]) async throws {
        let process = Process()
        process.executableURL = bridge
        process.arguments = arguments
        let stderr = Pipe()
        process.standardError = stderr
        process.standardOutput = FileHandle.nullDevice
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, any Error>) in
            process.terminationHandler = { p in
                let text = String(decoding: stderr.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                if p.terminationStatus == 0 {
                    done.resume()
                } else {
                    done.resume(throwing: BridgeError(text: text.trimmingCharacters(in: .whitespacesAndNewlines)))
                }
            }
            do { try process.run() } catch { done.resume(throwing: error) }
        }
    }

    private struct BridgeError: LocalizedError {
        let text: String
        var errorDescription: String? { text.isEmpty ? "muxa-bridge failed" : text }
    }
}
