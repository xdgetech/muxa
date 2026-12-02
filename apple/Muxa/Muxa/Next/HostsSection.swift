import MuxaSession
import SwiftUI

/// The saved hosts: turn each on or off, edit and add. Every host turned on
/// is connected at once (ADR 0109). The connect screen and the iPhone's
/// Settings tab show it, and present the editor for `editing`: a sheet on a
/// List's section does not open.
struct HostsSection: View {
    @Environment(NextModel.self) private var model
    @Binding var editing: HostDraft?

    var body: some View {
        Section {
            ForEach(model.hosts.hosts) { host in
                HStack {
                    Toggle(isOn: connects(host)) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(host.title).foregroundStyle(Palette.text)
                            if let state = state(host) {
                                Text(state).font(.caption).foregroundStyle(Palette.textSecondary)
                            }
                        }
                    }
                    .accessibilityIdentifier("host.connects.\(host.title)")
                    Button("Edit", systemImage: "info.circle") { editing = HostDraft(host) }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                        .frame(minWidth: minTouch, minHeight: minTouch)
                }
            }
            Button("Add Host", systemImage: "plus") { editing = HostDraft() }
                .accessibilityIdentifier("next.addhost")
        } header: {
            Text("Hosts")
        } footer: {
            if model.hosts.hosts.count > 1 {
                Text("Each host turned on keeps its own connection.")
            }
        }
        .listRowBackground(Palette.card)
    }

    private func connects(_ host: MuxaSession.Host) -> Binding<Bool> {
        Binding(
            get: { host.connects },
            set: { on in
                Task {
                    if on { await model.connect(to: host.id) } else { await model.disconnect(.saved(host.id)) }
                }
            })
    }

    private func state(_ host: MuxaSession.Host) -> String? {
        guard host.connects, let c = model.connections[.saved(host.id)] else { return nil }
        if c.duplicate { return "Shown as another entry" }
        return switch c.link {
        case .connected: "Connected"
        case .connecting: "Connecting…"
        case .reconnecting: "Reconnecting…"
        case .failed(let why): why
        case .offline: "Offline"
        }
    }
}

extension View {
    /// A Form or List on the mocks' ground, or on `formGround` where a pane sets it.
    func groundList() -> some View {
        modifier(GroundList())
    }
}

private struct GroundList: ViewModifier {
    @Environment(\.formGround) private var ground

    func body(content: Content) -> some View {
        content.scrollContentBackground(.hidden).background(ground)
    }
}

/// Nil reads the theme's ground when the view draws, so it follows a new theme.
private struct FormGroundKey: EnvironmentKey {
    static let defaultValue: Color? = nil
}

extension EnvironmentValues {
    /// What a Form is drawn on: the Mac's Settings pane is lighter than the ground.
    var formGround: Color {
        get { self[FormGroundKey.self] ?? Palette.ground }
        set { self[FormGroundKey.self] = newValue }
    }
}
