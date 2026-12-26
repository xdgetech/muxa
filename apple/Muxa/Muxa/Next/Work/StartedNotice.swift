import MuxaV2
import SwiftUI

/// A Task the user just started. It does not open by itself (ADR 0127).
struct StartedTask: Equatable {
    let id = UUID()
    let terminal: MuxaV2.Terminal
}

/// Says that a Task started, for a few seconds, with Open.
struct StartedNotice: View {
    @Environment(NextNavigation.self) private var nav

    /// Long enough to read and to reach with VoiceOver.
    private static let shownFor = Duration.seconds(8)

    var body: some View {
        if let started = nav.started {
            HStack(spacing: 12) {
                StateDot(color: TaskState.working.color)
                Text("Started “\(started.terminal.title)”").foregroundStyle(Palette.text).lineLimit(1)
                Button("Open") {
                    nav.started = nil
                    nav.open(started.terminal)
                }
                .buttonStyle(QuietButtonStyle())
                .accessibilityIdentifier("started.open")
            }
            .font(.system(size: 14))
            .padding(.leading, 14)
            .padding(.trailing, 8)
            .padding(.vertical, 8)
            .background(Palette.raised, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Palette.borderStrong))
            .padding(.horizontal, 16)
            .padding(.bottom, 64)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("started.notice")
            .task(id: started.id) {
                try? await Task.sleep(for: Self.shownFor)
                if !Task.isCancelled, nav.started?.id == started.id { nav.started = nil }
            }
        }
    }
}
