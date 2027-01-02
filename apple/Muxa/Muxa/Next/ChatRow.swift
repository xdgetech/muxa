import MuxaSession
import MuxaV2
import SwiftUI

/// One entry of a Chat. Its text selects in place, and its copy button takes all of it.
/// Equal for the same entry, so a reply that grows does not draw every row again.
struct ChatRow: View, @MainActor Equatable {
    let entry: ChatEntry
    let actions: MessageActions
    #if os(macOS)
    @State private var hovered = false
    #endif

    static func == (a: Self, b: Self) -> Bool { a.entry == b.entry }

    var body: some View {
        row
            .frame(maxWidth: .infinity, alignment: .leading)
            #if os(macOS)
            .contentShape(Rectangle())
            .onHover { hovered = $0 }
            // The text has its own menu; this one is for the space around it.
            .contextMenu {
                Button("Copy Message", action: actions.copyMessage)
                Button("Select Text", action: actions.selectText)
                Button("Copy Chat", action: actions.copyChat)
            }
            #endif
    }

    @ViewBuilder private var row: some View {
        switch entry.kind {
        case "user":
            VStack(alignment: .trailing, spacing: 2) {
                UserMessage(text: entry.text ?? "", actions: actions)
                copyButton
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
        case "tool":
            ToolCard(tool: entry.tool, actions: actions) { copyButton }
        case "notice":
            MessageText(content: .small(entry.text ?? ""), color: Palette.textTertiary, actions: actions, identifier: "chat.notice")
        default:
            VStack(alignment: .leading, spacing: 2) {
                MessageText(content: .markdown(entry.text ?? ""), actions: actions, identifier: "chat.assistant")
                copyButton
            }
        }
    }

    /// Its room is always there, so nothing moves when it shows.
    private var copyButton: some View {
        MessageCopyButton(actions: actions)
            #if os(macOS)
            .opacity(hovered ? 1 : 0)
            #endif
    }
}

/// A tool's line and the start of its result. Copy Message takes the whole result.
private struct ToolCard<Copy: View>: View {
    let tool: ChatTool?
    let actions: MessageActions
    @ViewBuilder let copyButton: Copy

    var body: some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: "wrench.and.screwdriver")
                .font(.caption)
                .foregroundStyle(Palette.textSecondary)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                MessageText(content: .console("\(tool?.name ?? "Tool") \(tool?.summary ?? "")", size: size(.caption1), lines: 2),
                            color: Palette.textSecondary, actions: actions, identifier: "chat.tool")
                if let result = tool?.result, !result.isEmpty {
                    MessageText(content: .console(result, size: size(.caption2), lines: 4),
                                color: tool?.error == true ? Palette.late : Palette.textTertiary, actions: actions, identifier: "chat.tool.result")
                }
                if let images = tool?.images, !images.isEmpty { ToolImages(images: images, source: actions.images) }
            }
            copyButton
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .card(radius: 10, border: true)
    }

    private func size(_ style: PlatformFont.TextStyle) -> CGFloat { PlatformFont.preferredFont(forTextStyle: style).pointSize }
}

/// What the user said. A long pasted text shows its first lines and a button for the
/// rest: all of it at once stops the app while the message appears.
private struct UserMessage: View {
    let text: String
    let actions: MessageActions
    @State private var open = false

    var body: some View {
        let head = MessageLines.fold(text, over: 40, to: 20)
        VStack(alignment: .leading, spacing: 0) {
            MessageText(content: .plain(open ? text : head ?? text), actions: actions, identifier: "chat.user")
            if head != nil {
                Button(open ? "Show Less" : "Show More") { open.toggle() }
                    .buttonStyle(.plain)
                    .font(.system(size: 13))
                    .foregroundStyle(Palette.accent)
                    .frame(minHeight: minTouch)
                    .contentShape(Rectangle())
                    .accessibilityIdentifier("chat.user.more")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Palette.raised, in: RoundedRectangle(cornerRadius: 12))
    }
}
