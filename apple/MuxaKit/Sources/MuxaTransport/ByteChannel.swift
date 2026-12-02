import Foundation

/// A running program as raw bytes both ways: protocol v2's transport.
/// Implementations: `SSHExec` (the app), `ProcessBytes` (macOS tests and tools).
public protocol ByteChannel: Sendable {
    /// Bytes as they arrive. Finishes when the program exits.
    var bytes: AsyncThrowingStream<Data, any Error> { get }
    func send(_ data: Data) async throws
    func close() async
}

public enum TransportError: Error, Equatable, Sendable {
    case closed
    /// The host presented a key that does not match the pinned one, or no key is pinned yet.
    case hostKeyMismatch(presented: HostKey)
    /// The host refused every login method offered: an unknown key or a wrong password.
    case notAuthorized
    /// Nothing answers on the SSH port: Remote Login is off, or no SSH server runs.
    case sshRefused
    /// The bridge command was not found on the host (exit 127): muxa is not installed.
    case bridgeMissing
    /// "Install for me" stopped with this exit code; `output` is the end of what it printed.
    case installFailed(exitCode: Int, output: String)
    case failed(String)
}
