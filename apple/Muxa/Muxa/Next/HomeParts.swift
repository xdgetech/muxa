import MuxaV2
import SwiftUI

/// The host and its link, with Disconnect: `Demo · connected`. With several
/// hosts: `2 hosts · 1 reconnecting`, and Disconnect per host (ADR 0109).
struct HostMenu: View {
    @Environment(NextModel.self) private var model

    var body: some View {
        Menu {
            if model.showsMarks {
                ForEach(model.shown, id: \.key) { c in
                    Button("Disconnect \(model.title(c.key))", systemImage: "xmark.circle") {
                        Task { await model.disconnect(c.key) }
                    }
                }
                Divider()
                Button("Disconnect All", systemImage: "xmark.circle") { Task { await model.disconnect() } }
            } else {
                Button("Disconnect", systemImage: "xmark.circle") { Task { await model.disconnect() } }
            }
        } label: {
            HStack(spacing: 6) {
                StateDot(color: allLinked ? Theme.connected : Theme.attention, size: 7)
                Text("\(model.connectionTitle) · \(state)")
            }
            .font(.system(size: 12.5))
            .foregroundStyle(Palette.textTertiary)
            .frame(minHeight: minTouch)
            .contentShape(Rectangle())
        }
        .accessibilityIdentifier("home.host")
    }

    private var allLinked: Bool { !model.shown.isEmpty && model.shown.allSatisfy(\.isConnected) }

    private var state: String {
        let down = model.shown.filter { !$0.isConnected }.count
        if model.showsMarks, down > 0, model.isConnected { return "\(down) reconnecting" }
        if case .reconnecting = model.link { return "reconnecting" }
        return model.isConnected ? "connected" : "offline"
    }
}

/// Shown while the link to a host is being restored.
struct LinkBanner: View {
    @Environment(NextModel.self) private var model

    var body: some View {
        if let text {
            Label(text, systemImage: "wifi.exclamationmark")
                .font(.caption)
                .foregroundStyle(Palette.textSecondary)
                .frame(maxWidth: .infinity)
                .padding(6)
                .background(Palette.surface)
        }
    }

    private var text: String? {
        if case .reconnecting(let why) = model.link { return "Reconnecting… \(why)" }
        guard model.showsMarks else { return nil }
        let down = model.shown.filter { if case .reconnecting = $0.link { true } else { false } }
        guard !down.isEmpty else { return nil }
        return "Reconnecting to " + down.map { model.title($0.key) }.joined(separator: ", ") + "…"
    }
}

/// Workspaces whose Routines the host could not read.
struct RoutineProblems: View {
    @Environment(NextModel.self) private var model

    var body: some View {
        let problems = model.shown.flatMap { c in c.routineProblems.map { (id: "\(c.key.stable)|\($0.workspace)", host: c.key, problem: $0) } }
        if !problems.isEmpty {
            Section("Cannot read") {
                ForEach(problems, id: \.id) { p in
                    VStack(alignment: .leading) {
                        HStack(spacing: 6) {
                            Text(p.problem.workspace)
                            if model.showsMarks { HostMark(text: model.mark(p.host)) }
                        }
                        Text(p.problem.reason).font(.caption).foregroundStyle(Palette.late)
                    }
                }
            }
        }
    }
}
