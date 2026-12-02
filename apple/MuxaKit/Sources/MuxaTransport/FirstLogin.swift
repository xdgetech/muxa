@preconcurrency import Citadel
import Foundation
import NIOCore

/// The first connection's password logins (ADR 0111): find the bridge and
/// check the host before the key is added, or install muxa. Each call logs in
/// once; the password is never stored. Only fixed scripts run.
public enum FirstLogin {
    /// What the probe found: the bridge's absolute path, or nil when muxa is
    /// not installed, and `doctor --json` (empty from a bridge without it).
    public struct Probe: Equatable, Sendable {
        public var bridge: String?
        public var report: Data

        public init(bridge: String?, report: Data = Data()) {
            self.bridge = bridge
            self.report = report
        }
    }

    /// The install line of the README, run by "Install for me".
    public static let installLine =
        "curl -fsSL https://github.com/xdgetech/muxa/releases/latest/download/install.sh | sh"

    static let mark = "muxa-bridge="

    /// An SSH exec runs a non-login shell, whose `PATH` often lacks Homebrew
    /// and `~/.local/bin`: the login shell's `PATH` comes first, then the
    /// usual folders and the Mac app's copy. The doctor runs with that `PATH` too.
    static let probeScript = """
        lp=$("${SHELL:-/bin/sh}" -lc 'printf "\\n%s\\n" "$PATH"' </dev/null 2>/dev/null | tail -n 1)
        [ -z "$lp" ] || PATH="$lp:$PATH"
        export PATH
        for c in "$(command -v muxa-bridge 2>/dev/null)" "$HOME/.local/bin/muxa-bridge" /opt/homebrew/bin/muxa-bridge /usr/local/bin/muxa-bridge /Applications/Muxa.app/Contents/Helpers/muxa-bridge; do
          case "$c" in /*) if [ -x "$c" ]; then printf '\(mark)%s\\n' "$c"; "$c" doctor --json 2>/dev/null; exit 0; fi ;; esac
        done
        printf '\(mark)\\n'
        """

    /// The probe's output: the mark line, then the doctor's JSON.
    static func parse(_ output: Data) throws -> Probe {
        let text = String(decoding: output, as: UTF8.self)
        guard let line = text.split(separator: "\n", omittingEmptySubsequences: false)
            .first(where: { $0.hasPrefix(mark) })
        else { throw TransportError.failed("the host did not answer the check") }
        let path = String(line.dropFirst(mark.count))
        guard !path.isEmpty else { return Probe(bridge: nil) }
        let rest = text.range(of: String(line) + "\n").map { String(text[$0.upperBound...]) } ?? ""
        return Probe(bridge: path, report: Data(rest.utf8))
    }

    /// A path a restricted key's `command=` runs as typed: absolute, and no
    /// character the shell would split or expand.
    public static func isPlainPath(_ path: String) -> Bool {
        path.hasPrefix("/") && path.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "/._+-".contains($0)) }
    }

    /// Logs in with `password` and finds the bridge.
    public static func probe(_ target: SSHTarget, password: String) async throws -> Probe {
        try await withLogin(target, password: password) { client in
            let output: ByteBuffer
            do {
                output = try await client.executeCommand(probeScript, maxResponseSize: 256 * 1024)
            } catch {
                throw TransportError.failed("could not check \(target.host): \(error)")
            }
            return try parse(Data(buffer: output))
        }
    }

    /// Logs in with `password` and runs `installLine`. Returns the end of its
    /// output, for the user to read when the install stops.
    public static func install(_ target: SSHTarget, password: String) async throws -> String {
        try await withLogin(target, password: password) { client in
            var output = ""
            do {
                for try await chunk in try await client.executeCommandStream(installLine) {
                    switch chunk {
                    case .stdout(let b), .stderr(let b): output += String(buffer: b)
                    }
                    if output.count > maxOutput { output = String(output.suffix(maxOutput)) }
                }
                return output
            } catch let failed as SSHClient.CommandFailed {
                throw TransportError.installFailed(exitCode: failed.exitCode, output: output)
            } catch {
                throw TransportError.failed("the install on \(target.host) stopped: \(error)")
            }
        }
    }

    private static let maxOutput = 16 * 1024

    /// Runs `body` in one password login, then closes it.
    static func withLogin<T>(
        _ target: SSHTarget, password: String, _ body: (SSHClient) async throws -> T
    ) async throws -> T {
        let client = try await login(target, password: password)
        do {
            let result = try await body(client)
            try? await client.close()
            return result
        } catch {
            try? await client.close()
            throw error
        }
    }

    /// A password login. The host key must already be pinned, as for `SSHExec.connect`.
    static func login(_ target: SSHTarget, password: String) async throws -> SSHClient {
        let check = HostKeyCheck(pinned: target.hostKey)
        do {
            return try await SSHClient.connect(
                host: target.host,
                port: target.port,
                authenticationMethod: .passwordBased(username: target.user, password: password),
                hostKeyValidator: .custom(check),
                reconnect: .never,
                connectTimeout: .seconds(15))
        } catch {
            throw TransportError.classify(error, rejected: check.rejected, host: target.host)
        }
    }
}
