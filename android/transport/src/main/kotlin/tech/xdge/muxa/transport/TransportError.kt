package tech.xdge.muxa.transport

sealed class TransportError(message: String) : Exception(message) {
    class Closed : TransportError("the connection is closed")

    /** The host presented a key that does not match the pinned one, or no key is pinned yet. */
    class HostKeyMismatch(val presented: HostKey) : TransportError("the host key is not the trusted one")

    /** The host refused every login method offered: an unknown key or a wrong password. */
    class NotAuthorized : TransportError("the host refused the login")

    /** Nothing answers on the SSH port: Remote Login is off, or no SSH server runs. */
    class SshRefused : TransportError("the host does not accept SSH")

    /** The bridge command was not found on the host (exit 127): muxa is not installed. */
    class BridgeMissing : TransportError("muxa is not installed on the host")

    /** "Install for me" stopped with [exitCode]; [output] is the end of what it printed. */
    class InstallFailed(val exitCode: Int, val output: String) : TransportError("the install stopped (exit $exitCode)")

    class Failed(message: String) : TransportError(message)
}
