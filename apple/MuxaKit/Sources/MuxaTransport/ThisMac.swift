/// This Mac as a host (ADR 0111): what the Mac app's Connect screen offers.
/// The app reads the facts; this decides. No i/o, so it is tested anywhere.
public enum ThisMac: Equatable, Sendable {
    /// The daemon's socket exists: connect to it.
    case running
    /// A build without `Contents/Helpers/muxa-bridge`: nothing to set up.
    case noHelpers
    /// Not set up by the app. `fromTerminal`: the CLI's LaunchAgent file
    /// exists, and setting up replaces it.
    case notSetUp(fromTerminal: Bool)
    /// Registered, but Login Items has it turned off.
    case needsApproval
    /// Registered and allowed, and no socket yet.
    case notAnswering

    /// The app's LaunchAgent, as `SMAppService` reports it.
    public enum Service: Equatable, Sendable {
        case notRegistered, enabled, requiresApproval, notFound
    }

    /// The label of the LaunchAgent, the app's and `daemon install`'s alike.
    public static let label = "tech.xdge.muxa.daemon"
    /// The app's copy of it, in `Contents/Library/LaunchAgents`.
    public static let plistName = "\(label).plist"

    public static func state(socket: Bool, helpers: Bool, service: Service, terminalAgent: Bool) -> ThisMac {
        if socket { return .running }
        guard helpers else { return .noHelpers }
        switch service {
        case .requiresApproval: return .needsApproval
        case .enabled: return .notAnswering
        case .notRegistered, .notFound: return .notSetUp(fromTerminal: terminalAgent)
        }
    }
}
