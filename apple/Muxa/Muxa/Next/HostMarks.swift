import MuxaV2
import SwiftUI

/// The host mark of ADR 0109: a short label on rows and groups while several
/// hosts are connected. With one host nothing shows.
struct HostMark: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(Palette.textSecondary)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 5)
            .background(Palette.pill, in: RoundedRectangle(cornerRadius: 5))
            .overlay(RoundedRectangle(cornerRadius: 5).stroke(Palette.borderStrong))
            .accessibilityLabel("on \(text)")
    }
}

/// The mark of the host a row's id came from.
struct RowHostMark: View {
    @Environment(NextModel.self) private var model
    let id: String?

    var body: some View {
        if let text = model.mark(of: id) { HostMark(text: text) }
    }
}

/// A group's mark, and the host's state while it is not connected.
struct HostGroupMark: View {
    @Environment(NextModel.self) private var model
    let host: HostRef

    var body: some View {
        if model.showsMarks {
            HostMark(text: model.mark(host))
            if let state = model.staleText(host) {
                Text(state).font(.system(size: 11)).foregroundStyle(Palette.textTertiary).lineLimit(1)
            }
        }
    }
}

extension NextModel {
    /// The host is not connected: its rows show what it last sent.
    func isStaleHost(_ key: HostRef?) -> Bool {
        guard let key else { return false }
        return connections[key]?.isConnected != true
    }

    /// "Reconnecting… · as of 10:42" for a host that is not connected.
    func staleText(_ key: HostRef) -> String? {
        guard let c = connections[key], !c.isConnected else { return nil }
        let state = switch c.link {
        case .reconnecting, .connecting: "Reconnecting…"
        default: "Offline"
        }
        guard let at = c.updatedAt else { return state }
        return "\(state) · as of \(at.formatted(date: .omitted, time: .shortened))"
    }
}

extension View {
    /// Dims the row of `id` while its host is not connected: it shows what
    /// the host last sent. It still opens, to read.
    func staleDimmed(_ id: String) -> some View { modifier(StaleDimmed(id: id)) }
}

private struct StaleDimmed: ViewModifier {
    @Environment(NextModel.self) private var model
    let id: String

    func body(content: Content) -> some View {
        content.opacity(model.isStale(id) ? 0.55 : 1)
    }
}

/// Which host Settings, Routines, Bots and Host resources show while several
/// are connected (ADR 0109); nothing with one host.
struct ScopeHostPicker: View {
    @Environment(NextModel.self) private var model

    var body: some View {
        if model.showsMarks {
            Picker("Host", selection: choice) {
                ForEach(model.shown, id: \.key) { c in
                    Text(model.title(c.key)).tag(Optional(c.key))
                }
            }
            .accessibilityIdentifier("scope.host")
        }
    }

    private var choice: Binding<HostRef?> {
        Binding(get: { model.scope?.key }, set: { model.scopeKey = $0 })
    }
}

extension NextModel {
    /// Changes when the host in scope or its link does: pages that load the
    /// scope's Settings run again on it.
    var scopeLoad: String { "\(scope?.key.stable ?? "")|\(scope?.isConnected == true)" }
}

private struct SettingsHostKey: EnvironmentKey {
    static let defaultValue: HostRef? = nil
}

extension EnvironmentValues {
    /// The host whose settings the editors inside read and write: a Bot's
    /// page sets its Bot's host. Nil is the host in scope (ADR 0109, addendum 2).
    var settingsHost: HostRef? {
        get { self[SettingsHostKey.self] }
        set { self[SettingsHostKey.self] = newValue }
    }
}
