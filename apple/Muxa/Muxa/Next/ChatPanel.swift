import MuxaSession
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
                let opened = await model.openChatWhenReady(terminal)
                // The user left while it opened, so nothing else would close it.
                if Task.isCancelled {
                    if let opened { Task { await model.closeChat(opened) } }
                } else {
                    chat = opened
                }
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
    @Environment(NextModel.self) private var model
    let terminal: MuxaV2.Terminal
    let visible: Bool
    var focusesOnOpen = false
    @State private var chat: UInt32?

    var body: some View {
        if visible {
            ChatView(terminal: terminal, chat: $chat, draft: model.drafts[.task(terminal.id)], focusesOnOpen: focusesOnOpen)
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
    let draft: MessageDraft
    /// A Bot chat takes the keyboard when it opens, so the user types at once.
    var focusesOnOpen = false
    /// Sends a message another way than as terminal input, and says whether it
    /// went; the terminal need not be on screen then (the Workspace Bot).
    var deliver: ((_ text: String, _ images: [String]) async -> Bool)?
    /// The host of a Workspace Bot, which keeps the images of a message to it.
    var botHost: HostRef?
    var takes = BotTakes.files
    /// Shows the terminal; nil switches the Task screen to it.
    var openTerminal: (() -> Void)?
    @FocusState private var fieldFocused: Bool
    /// An input method commits a sent text again at once; the same text later is the user's.
    private static let commitWindow: TimeInterval = 0.3
    @State private var selecting: SelectableNote?
    /// The last entry is on screen. A reader of older entries keeps their place
    /// when the conversation grows.
    @State private var atEnd = true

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
        .dropsImages(into: images, takes)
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
                        .onAppear { atEnd = true }
                        .onDisappear { atEnd = false }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                #if os(macOS)
                .keepsListPlace()
                #endif
                .accessibilityIdentifier("chat.list")
                .sheet(item: $selecting) { SelectTextSheet(title: $0.title, text: $0.text) }
                .onAppear { proxy.scrollTo("end", anchor: .bottom) }
                // The last entry also changes in place: a reply grows, a tool gets its result.
                .onChange(of: entries.last) { if atEnd { proxy.scrollTo("end", anchor: .bottom) } }
            }
            if let prompt {
                PromptCard(prompt: prompt, pick: send, openTerminal: openTerminal)
            } else if model.needsYou.contains(where: { $0.id == terminal.id }) {
                PromptCard(prompt: nil, pick: send, openTerminal: openTerminal)
            }
            composer
            if let error = model.requestError {
                Text(error).font(.caption).foregroundStyle(Palette.late).padding(.bottom, 4)
            }
        }
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 6) {
            ImageStrip(images: images)
            HStack(spacing: 8) {
                if takes != .nothing { ImageButton(images: images, takes: takes) }
                field
                SendButton(disabled: draft.isEmpty || images.busy, action: sendDraft)
                    .accessibilityIdentifier("chat.send")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
    }

    private var images: ComposerImages { draft.images }

    private var field: some View {
        TextEditor(text: Bindable(draft).text)
            .font(.body)
            .scrollContentBackground(.hidden)
            .frame(height: 72)
            .focused($fieldFocused)
            .editorReturnSends(sendDraft)
            // Once per appearance, so a growing transcript never takes focus back.
            .onAppear { if focusesOnOpen { fieldFocused = true } }
            .accessibilityLabel("Message the agent")
            .onChange(of: draft.text) { _, typed in
                guard let sent = draft.committed else { return }
                let again = typed.trimmingCharacters(in: .whitespacesAndNewlines) == sent.text
                if again, Date.now.timeIntervalSince(sent.at) < Self.commitWindow { draft.text = "" } else if !typed.isEmpty { draft.committed = nil }
            }
            .padding(.horizontal, 4)
            .fieldWell(radius: 12)
            .overlay(alignment: .topLeading) {
                if draft.text.isEmpty {
                    Text("Message the agent")
                        .foregroundStyle(Palette.textTertiary)
                        .padding(.leading, 9)
                        .padding(.top, 8)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .disabled(images.sending)
            .pastesImages(into: images, focused: fieldFocused, takes)
            .accessibilityIdentifier("chat.field")
    }

    private func sendDraft() {
        guard !images.busy else { return }
        guard images.isEmpty else { return sendImages() }
        let text = draft.line
        guard !text.isEmpty else { return }
        // A field still composing (Japanese input) writes its marked text back
        // after a clear. Leaving the field makes it commit now; the clear then
        // comes on the next turn, after the commit, and the field takes focus again.
        fieldFocused = false
        draft.committed = (text, .now)
        draft.text = ""
        atEnd = true
        Task { @MainActor in
            draft.text = ""
            fieldFocused = true
            let went = if let deliver { await deliver(text, []) } else { await model.sendMessage(text, to: terminal) }
            if !went { draft.restore(text) }
        }
    }

    /// The text stays until the message went, unlike `sendDraft`: an upload takes
    /// time and can fail. The host sends it, so the text and paths are one message.
    private func sendImages() {
        fieldFocused = false
        atEnd = true
        let text = draft.line
        Task { @MainActor in
            let went = await draft.send {
                await images.send(text, to: botHost.map(ImageRecipient.bot) ?? .task(terminal.id), model: model) { message, images in
                    if let deliver { await deliver(message, images) } else { await model.tellTask(message, terminal.id) }
                }
            }
            if went { draft.committed = (text, .now) }
            fieldFocused = true
        }
    }

    private func send(_ input: String) {
        Task {
            if deliver == nil { await model.send(input, to: terminal.id) } else { await model.answer(input, to: terminal) }
        }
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
            UserMessage(text: entry.text ?? "")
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

/// What the user said. A long pasted text shows its first lines and a button for the
/// rest: all of it at once stops the app while the message appears.
private struct UserMessage: View {
    let text: String
    @State private var open = false

    var body: some View {
        let head = MessageLines.fold(text, over: 40, to: 20)
        VStack(alignment: .leading, spacing: 0) {
            Text(open ? text : head ?? text)
                .foregroundStyle(Palette.text)
                .textSelection(.enabled)
                .accessibilityIdentifier("chat.user")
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
        .frame(maxWidth: .infinity, alignment: .trailing)
    }
}

/// The choice the agent waits on, as buttons that send the checked input.
/// Without checked options, or with no prompt known while the agent waits,
/// it sends the user to the terminal: muxa never guesses a menu's keys.
struct PromptCard: View {
    @Environment(NextNavigation.self) private var nav
    let prompt: ChatPrompt?
    var pick: (String) -> Void
    /// Shows the terminal; nil switches the Task screen to it.
    var openTerminal: (() -> Void)?
    @State private var questionHeight: CGFloat = 0
    /// A long question scrolls inside the card, so the options and the field stay on screen.
    private let maxQuestion: CGFloat = 200

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                StateDot(color: TaskState.needsYou.color)
                Text(prompt?.title ?? "The agent waits in the terminal")
                    .font(.headline).foregroundStyle(Palette.text)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let q = prompt?.question { question(q) }
            if let options = prompt?.options, !options.isEmpty {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { buttons(options, wide: false) }
                    VStack(spacing: 8) { buttons(options, wide: true) }
                }
            } else {
                handoff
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

    private func question(_ text: String) -> some View {
        ScrollView {
            MarkdownText(text: text)
                .frame(maxWidth: .infinity, alignment: .leading)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { questionHeight = $0 }
        }
        .frame(height: min(max(questionHeight, 1), maxQuestion))
        .accessibilityIdentifier("chat.prompt.question")
    }

    /// One line each side by side when they fit, else one full-width button per row.
    @ViewBuilder private func buttons(_ options: [ChatOption], wide: Bool) -> some View {
        ForEach(options) { o in
            Button { pick(o.input) } label: {
                Text(o.label)
                    .multilineTextAlignment(.center)
                    .lineLimit(wide ? nil : 1)
                    .fixedSize(horizontal: !wide, vertical: true)
                    .padding(.vertical, wide ? 8 : 0)
                    .frame(maxWidth: wide ? .infinity : nil)
            }
            .modifier(OptionStyle(cancel: o.cancel == true))
            .accessibilityIdentifier("chat.option.\(o.label)")
        }
    }

    private var handoff: some View {
        HStack(spacing: 10) {
            Text("Answer it in the Terminal.")
                .font(.subheadline).foregroundStyle(Palette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button("Open Terminal") { if let openTerminal { openTerminal() } else { nav.taskView = .terminal } }
                .buttonStyle(FilledButtonStyle(fill: TaskState.needsYou.color, text: Palette.onAmber))
                .accessibilityIdentifier("chat.prompt.terminal")
        }
    }
}

private struct OptionStyle: ViewModifier {
    let cancel: Bool

    func body(content: Content) -> some View {
        if cancel {
            content.buttonStyle(QuietButtonStyle())
        } else {
            content.buttonStyle(FilledButtonStyle(fill: TaskState.needsYou.color, text: Palette.onAmber))
        }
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

    /// The question on one plain line, for a bar with no room for Markdown.
    var plainQuestion: String? {
        question.map { $0.replacingOccurrences(of: "**", with: "").split(whereSeparator: \.isNewline).joined(separator: " ") }
    }

    /// The option a single Approve button sends: the first that goes on. A question
    /// has none: its first option is one answer among several, not "go on".
    var approve: ChatOption? { kind == "question" ? nil : options.first { $0.cancel != true } }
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
