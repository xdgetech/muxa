import MuxaV2
import SwiftUI

/// Keeps a Task agent's chat open while the view is shown. The Task screen
/// holds it, so the Needs-you bar sees the prompt also on the Terminal segment.
private struct ChatLink: ViewModifier {
    @Environment(NextModel.self) private var model
    let terminal: String
    @Binding var chat: UInt32?

    func body(content: Content) -> some View {
        content
            .task(id: terminal) {
                close()
                chat = await model.openChatWhenReady(terminal)
            }
            .onDisappear { close() }
    }

    private func close() {
        guard let n = chat else { return }
        chat = nil
        Task { await model.closeChat(n) }
    }
}

extension View {
    func chatLink(_ terminal: String, chat: Binding<UInt32?>) -> some View {
        modifier(ChatLink(terminal: terminal, chat: chat))
    }
}

/// Chat with its own conversation: the Mac's panel beside Focus.
struct ChatPanel: View {
    let terminal: MuxaV2.Terminal
    let visible: Bool
    var focusesOnOpen = false
    @State private var chat: UInt32?
    @State private var draft = ""

    var body: some View {
        if visible {
            ChatView(terminal: terminal, chat: $chat, draft: $draft, focusesOnOpen: focusesOnOpen)
                .chatLink(terminal.id, chat: $chat)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Palette.surface)
        }
    }
}

/// Chat (plan F4): the conversation of a Task's agent from its own records,
/// the choice it waits on, and a message field. Answers go to the terminal
/// as input; muxa never answers a menu by itself.
struct ChatView: View {
    @Environment(NextModel.self) private var model
    let terminal: MuxaV2.Terminal
    @Binding var chat: UInt32?
    @Binding var draft: String
    /// A Bot chat takes the keyboard when it opens, so the user types at once.
    var focusesOnOpen = false
    @FocusState private var fieldFocused: Bool
    /// The text just sent: an input method that commits it again after the clear is undone.
    @State private var sent: String?
    @State private var selecting: SelectableNote?

    var body: some View {
        Group {
            if let chat, let reason = model.chatEnded[chat] {
                ContentUnavailableView {
                    Label("The chat ended", systemImage: "bubble.left.and.exclamationmark.bubble.right")
                } description: {
                    Text(reason)
                } actions: {
                    Button("Open Again") { Task { await reopen() } }
                }
            } else if let chat, let entries = model.chats[chat] {
                conversation(entries, prompt: model.chatPrompts[chat])
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(Palette.ground)
    }

    private func conversation(_ entries: [ChatEntry], prompt: ChatPrompt?) -> some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                List {
                    ForEach(entries) { entry in
                        ChatRow(entry: entry)
                            .contextMenu {
                                Button("Copy Message") { Clipboard.copy(entry.copyText) }
                                    .accessibilityIdentifier("chat.copy.message")
                                Button("Select Text") { selecting = SelectableNote(title: "Message", text: entry.copyText) }
                                    .accessibilityIdentifier("chat.select")
                                Button("Copy Chat") { Clipboard.copy(ChatEntry.transcript(entries)) }
                                    .accessibilityIdentifier("chat.copy.chat")
                            }
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
                    }
                    Color.clear.frame(height: 1).id("end").listRowBackground(Color.clear).listRowSeparator(.hidden)
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .accessibilityIdentifier("chat.list")
                .sheet(item: $selecting) { SelectTextSheet(title: $0.title, text: $0.text) }
                .onAppear { proxy.scrollTo("end", anchor: .bottom) }
                // The last entry also changes in place: a reply grows, a tool gets its result.
                .onChange(of: entries.last) { proxy.scrollTo("end", anchor: .bottom) }
            }
            if let prompt { PromptCard(prompt: prompt) { send($0) } }
            composer
            if let error = model.requestError {
                Text(error).font(.caption).foregroundStyle(Palette.late).padding(.bottom, 4)
            }
        }
    }

    private var composer: some View {
        HStack(spacing: 8) {
            TextEditor(text: $draft)
                .font(.body)
                .scrollContentBackground(.hidden)
                .frame(height: 72)
                .focused($fieldFocused)
                // Once per appearance, so a growing transcript never takes focus back.
                .onAppear { if focusesOnOpen { fieldFocused = true } }
                .accessibilityLabel("Message the agent")
                .onChange(of: draft) { _, typed in
                    guard let sent else { return }
                    if typed.trimmingCharacters(in: .whitespacesAndNewlines) == sent { draft = "" } else if !typed.isEmpty { self.sent = nil }
                }
                .padding(.horizontal, 4)
                .fieldWell(radius: 12)
                .overlay(alignment: .topLeading) {
                    if draft.isEmpty {
                        Text("Message the agent")
                            .foregroundStyle(Palette.textTertiary)
                            .padding(.leading, 9)
                            .padding(.top, 8)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
                .accessibilityIdentifier("chat.field")
            SendButton(disabled: draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, action: sendDraft)
                .accessibilityIdentifier("chat.send")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
    }

    private func sendDraft() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        // A field still composing (Japanese input) writes its marked text back
        // after a clear. Leaving the field makes it commit now; the clear then
        // comes on the next turn, after the commit, and the field takes focus again.
        fieldFocused = false
        sent = text
        draft = ""
        Task { await model.sendMessage(text, to: terminal.id) }
        Task { @MainActor in
            draft = ""
            fieldFocused = true
        }
    }

    private func send(_ input: String) {
        Task { await model.send(input, to: terminal.id) }
    }

    private func reopen() async {
        if let n = chat { await model.closeChat(n) }
        chat = await model.openChat(terminal.id)
    }
}

private struct ChatRow: View {
    let entry: ChatEntry

    var body: some View {
        switch entry.kind {
        case "user":
            Text(entry.text ?? "")
                .foregroundStyle(Palette.text)
                .textSelection(.enabled)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(Palette.raised, in: RoundedRectangle(cornerRadius: 12))
                .frame(maxWidth: .infinity, alignment: .trailing)
                .accessibilityIdentifier("chat.user")
        case "tool":
            VStack(alignment: .leading, spacing: 2) {
                Label("\(entry.tool?.name ?? "Tool") \(entry.tool?.summary ?? "")", systemImage: "wrench.and.screwdriver")
                    .font(.caption.monospaced())
                    .foregroundStyle(Palette.textSecondary)
                    .lineLimit(2)
                    .textSelection(.enabled)
                if let result = entry.tool?.result {
                    Text(result).font(.caption2.monospaced())
                        .foregroundStyle(entry.tool?.error == true ? Palette.late : Palette.textTertiary)
                        .lineLimit(4)
                        .textSelection(.enabled)
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .card(radius: 10, border: true)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("chat.tool")
        case "notice":
            Text(entry.text ?? "").font(.caption).foregroundStyle(Palette.textTertiary).textSelection(.enabled)
        default:
            MarkdownText(text: entry.text ?? "")
                .accessibilityIdentifier("chat.assistant")
        }
    }
}

/// The choice the agent waits on, as buttons that send the checked input.
private struct PromptCard: View {
    let prompt: ChatPrompt
    var pick: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                StateDot(color: TaskState.needsYou.color)
                Text(prompt.title).font(.headline).foregroundStyle(Palette.text)
            }
            if let q = prompt.question { Text(q).foregroundStyle(Palette.text) }
            HStack {
                ForEach(prompt.options) { o in
                    if o.cancel == true {
                        Button(o.label, role: .cancel) { pick(o.input) }
                            .buttonStyle(QuietButtonStyle())
                            .accessibilityIdentifier("chat.option.\(o.label)")
                    } else {
                        Button(o.label) { pick(o.input) }
                            .buttonStyle(FilledButtonStyle(fill: TaskState.needsYou.color, text: Palette.onAmber))
                            .accessibilityIdentifier("chat.option.\(o.label)")
                    }
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.promptBack, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Palette.promptBorder))
        .padding(.horizontal, 10)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("chat.prompt")
    }
}

extension ChatPrompt {
    /// What the agent waits for, in a few words.
    var title: String {
        switch kind {
        case "permission": "The agent asks to go on"
        case "question": "The agent asks"
        case "plan": "The agent asks to leave plan mode"
        default: "The agent waits"
        }
    }

    /// The option a single Approve button sends: the first that goes on.
    var approve: ChatOption? { options.first { $0.cancel != true } }
}

extension ChatEntry {
    /// The entry as plain text: a message's own Markdown, a tool's line and result.
    var copyText: String {
        guard kind == "tool" else { return text ?? "" }
        let line = [tool?.name ?? "Tool", tool?.summary].compactMap { $0 }.joined(separator: " ")
        return [line, tool?.result].compactMap { $0 }.joined(separator: "\n")
    }

    /// The whole conversation, one entry per paragraph. The user's lines start
    /// with `You:`, since a pasted chat has no bubbles to tell them apart.
    static func transcript(_ entries: [ChatEntry]) -> String {
        entries.map { $0.kind == "user" ? "You: \($0.copyText)" : $0.copyText }
            .filter { !$0.isEmpty }
            .joined(separator: "\n\n")
    }
}
