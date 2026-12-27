import MuxaV2
import SwiftUI

/// The messages without a place (ADR 0128): where each went, or the places to pick from.
struct FilingRows: View {
    @Environment(NextModel.self) private var model
    @Environment(NextNavigation.self) private var nav

    var body: some View {
        let all = model.filingsShown
        if !all.isEmpty {
            let rows = VStack(spacing: 8) { ForEach(all) { row($0) } }
            ViewThatFits(in: .vertical) {
                rows
                ScrollView { rows }
            }
        }
    }

    private func row(_ f: HostFiling) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(heading(f)).font(.system(size: 14, weight: .medium)).foregroundStyle(Palette.text)
                        .accessibilityIdentifier("filing.state")
                    Text(f.filing.summary).font(.system(size: 12.5)).foregroundStyle(Palette.textSecondary).lineLimit(1)
                }
                Spacer(minLength: 6)
                if let project = f.project, f.filing.isSent {
                    Button("Open Chat") { nav.openProject(project, chat: true) }
                        .buttonStyle(QuietButtonStyle())
                        .accessibilityIdentifier("work.chat")
                }
                Button(f.filing.isSent ? "Hide" : "Delete Message", systemImage: "xmark") { Task { await model.drop(f) } }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.plain)
                    .foregroundStyle(Palette.textTertiary)
                    .frame(minWidth: minTouch, minHeight: minTouch)
                    .contentShape(Rectangle())
                    .accessibilityIdentifier("filing.drop")
            }
            if !f.filing.isSent {
                if let error = f.filing.error {
                    Text(error).font(.system(size: 13)).foregroundStyle(Theme.failure)
                }
                places(f)
            }
        }
        .padding(.leading, 14)
        .padding(.trailing, 6)
        .padding(.vertical, 8)
        .card(radius: 12, border: true)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("filing.\(f.filing.id)")
    }

    private func heading(_ f: HostFiling) -> String {
        switch f.filing.state {
        case "sent": "Sent to \(f.filing.place?.title ?? "the Bot")"
        case "finding": "Finding the place…"
        case "choose": "Where does this belong?"
        default: f.filing.state
        }
    }

    private func places(_ f: HostFiling) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(f.filing.choices, id: \.self) { p in
                Button(p.title) { Task { await model.send(f, to: p) } }
                    .buttonStyle(QuietButtonStyle())
                    .accessibilityIdentifier("filing.choice.\(p.title)")
            }
            Menu(f.filing.choices.isEmpty ? "Choose a Place" : "Another Place") {
                ForEach(model.filingPlaces(on: f.host), id: \.self) { p in
                    Button(p.title) { Task { await model.send(f, to: p) } }
                }
            }
            .fixedSize()
            .frame(minHeight: minTouch)
            .accessibilityIdentifier("filing.places")
        }
    }
}
