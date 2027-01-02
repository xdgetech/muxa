import SwiftUI

/// The way back to the end of a Chat, while the user reads further up. It has a
/// row of its own, so it covers no text, and neither the prompt card nor the field.
struct LatestMessageRow: View {
    /// Something came while the user read further up.
    let news: Bool
    let jump: () -> Void

    var body: some View {
        Button(action: jump) {
            Label(news ? "New messages" : "Latest message", systemImage: "arrow.down")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(news ? ThemeStore.shared.color(.onAccent) : Palette.text)
                .padding(.horizontal, 14)
                .frame(height: 28)
                .background(news ? Palette.accent : Palette.raised, in: Capsule())
                .overlay(Capsule().stroke(news ? .clear : Palette.borderStrong))
                .frame(minHeight: Self.height)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        #if os(iOS)
        // On the Mac the key is the Go menu's, where the user can change it.
        .keyboardShortcut(.downArrow, modifiers: [.command, .control])
        #endif
        .accessibilityLabel(news ? "Go to the new messages" : "Go to the latest message")
        .accessibilityIdentifier("chat.latest")
        .frame(maxWidth: .infinity)
        .overlay(alignment: .top) { Divider() }
    }

    #if os(iOS)
    private static let height: CGFloat = minTouch
    #else
    private static let height: CGFloat = 36
    #endif
}
