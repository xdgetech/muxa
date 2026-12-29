import SwiftUI

enum CopyFeedback {
    /// How long a copy button shows that it copied.
    static let time = Duration.seconds(1.5)
}

/// Copies a message. Holding it on a phone or a tablet also offers Select Text and Copy Chat.
struct MessageCopyButton: View {
    let actions: MessageActions
    @State private var copied = false

    var body: some View {
        #if os(macOS)
        Button(action: copy) { icon.frame(width: 22, height: Self.height) }
            .buttonStyle(.plain)
            .help("Copy the message")
            .accessibilityLabel("Copy Message")
            .accessibilityIdentifier("chat.copy")
        #else
        Menu {
            Button("Copy Message", action: actions.copyMessage)
            Button("Select Text", action: actions.selectText).accessibilityIdentifier("chat.select")
            Button("Copy Chat", action: actions.copyChat).accessibilityIdentifier("chat.copy.chat")
        } label: {
            icon.frame(width: minTouch, height: Self.height, alignment: .leading)
        } primaryAction: {
            copy()
        }
        .accessibilityLabel("Copy Message")
        .accessibilityIdentifier("chat.copy")
        #endif
    }

    #if os(macOS)
    static let height: CGFloat = 18
    #else
    static let height: CGFloat = 32
    #endif

    private var icon: some View {
        Image(systemName: copied ? "checkmark" : "doc.on.doc")
            .font(.system(size: 11))
            .foregroundStyle(copied ? Palette.accent : Palette.textTertiary)
            .contentShape(Rectangle())
    }

    private func copy() {
        actions.copyMessage()
        copied = true
        Task {
            try? await Task.sleep(for: CopyFeedback.time)
            copied = false
        }
    }
}
