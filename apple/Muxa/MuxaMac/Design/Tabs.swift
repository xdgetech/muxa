import SwiftUI

/// The mocks' tab bar: titles with a 2 pt underline under the picked one.
struct UnderlineTabs<Tag: Hashable>: View {
    let tabs: [(title: String, tag: Tag, id: String)]
    @Binding var selection: Tag

    var body: some View {
        HStack(spacing: 2) {
            ForEach(tabs, id: \.id) { tab in
                let on = tab.tag == selection
                Button { selection = tab.tag } label: {
                    Text(tab.title)
                        .font(.system(size: 13, weight: on ? .semibold : .medium))
                        .foregroundStyle(on ? Palette.text : Palette.textSecondary)
                        .padding(.horizontal, 14)
                        .frame(height: 34)
                        .overlay(alignment: .bottom) {
                            Rectangle().fill(on ? Palette.text : .clear).frame(height: 2)
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier(tab.id)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
            Spacer(minLength: 0)
        }
        .overlay(alignment: .bottom) { Rectangle().fill(Palette.border).frame(height: 1) }
    }
}

/// The Inbox/Work/Bots switch of the header: three segments with their keys.
/// None is on in Focus, which is not a main place (ADR 0127).
struct ModeSwitch: View {
    enum Mode { case home, work, bots, focus }

    @Environment(NextNavigation.self) private var nav
    let mode: Mode

    var body: some View {
        HStack(spacing: 4) {
            segment("Inbox", key: Shortcut.home.display, on: mode == .home, id: "mode.home") {
                nav.focus = false
                nav.tab = .inbox
            }
            segment("Projects", key: Shortcut.work.display, on: mode == .work, id: "mode.work") {
                nav.focus = false
                nav.tab = .tasks
            }
            segment("Bots", key: Shortcut.bots.display, on: mode == .bots, id: "mode.bots") {
                nav.focus = false
                nav.tab = .bots
            }
        }
        .padding(3)
        // Its own width, so the header's Task tabs are what gives way.
        .fixedSize()
        .background(Palette.ground, in: RoundedRectangle(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Palette.border))
    }

    private func segment(_ title: String, key: String, on: Bool, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Text(title).fontWeight(on ? .semibold : .regular)
                KeyHint(key)
            }
            .font(.system(size: 13))
            .foregroundStyle(on ? Palette.text : Palette.textSecondary)
            .padding(.horizontal, 12)
            .frame(minHeight: 30)
            .background(on ? Palette.selected : .clear, in: RoundedRectangle(cornerRadius: 7))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(id)
    }
}
