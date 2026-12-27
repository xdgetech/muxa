import MuxaV2
import SwiftUI

/// The folded other terminals at the end of the sidebars of Focus and Projects.
/// They start closed: Tasks are what the sidebars are for.
struct OtherTerminalsSection: View {
    @Environment(NextModel.self) private var model
    let selected: String?
    let pick: (MuxaV2.Terminal) -> Void
    @State private var open = false

    var body: some View {
        if !model.focusOthers.isEmpty {
            Button { open.toggle() } label: {
                HStack(spacing: 6) {
                    FoldMark(open: open)
                    SectionLabel(title: OtherTerminals.title)
                    Spacer()
                    Text(OtherTerminals.count(model.focusOthers.count))
                        .font(.system(size: 11))
                }
                .foregroundStyle(Palette.textTertiary)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .otherTerminalsToggle(open: open)
            .sidebarHeading()
            if open {
                ForEach(model.focusOthers) { t in
                    FocusTaskRow(terminal: t, style: .other, loop: model.loops[t.id], selected: t.id == selected) { pick(t) }
                }
            }
        }
    }
}
