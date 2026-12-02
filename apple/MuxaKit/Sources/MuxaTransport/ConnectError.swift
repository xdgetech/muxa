@preconcurrency import Citadel
import Foundation
import NIOCore
import NIOPosix

extension TransportError {
    /// The error of an SSH login, named by its cause.
    static func classify(_ error: any Error, rejected: HostKey?, host: String) -> TransportError {
        if let rejected { return .hostKeyMismatch(presented: rejected) }
        if case SSHClientError.allAuthenticationOptionsFailed = error { return .notAuthorized }
        if isRefused(error) { return .sshRefused }
        return .failed("cannot connect to \(host): \(error)")
    }

    /// The exec's exit: 127 is the shell's "command not found".
    static func classify(exit error: any Error) -> any Error {
        if let failed = error as? SSHClient.CommandFailed, failed.exitCode == 127 { return TransportError.bridgeMissing }
        return error
    }

    /// A TCP connection refused on every address tried.
    static func isRefused(_ error: any Error) -> Bool {
        if let io = error as? IOError { return io.errnoCode == ECONNREFUSED }
        if let all = error as? NIOConnectionError {
            let errors = all.connectionErrors.map(\.error)
            return !errors.isEmpty && errors.allSatisfy(isRefused)
        }
        return false
    }
}
