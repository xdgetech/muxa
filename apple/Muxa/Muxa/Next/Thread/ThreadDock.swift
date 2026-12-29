import MuxaV2
import SwiftUI

/// How the user decides, at the bottom of a Thread's page and of an open output:
/// the main button of the picked card, and one field whose text goes where the
/// card says (ADR 0132).
struct ThreadDock: View {
    @Environment(NextModel.self) private var model
    @Environment(NextNavigation.self) private var nav
    let thread: WorkThread
    let card: ThreadTopic
    let draft: MessageDraft
    /// The button beside the field, as a wide window has room for.
    let wide: Bool
    /// Something else happens before a sheet or Focus opens, such as closing the output.
    var leave: () -> Void = {}
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let agent = model.asking(card) {
                AgentPrompt(terminal: agent)
                    .id(agent.id)
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("thread.asks.\(agent.id)")
            } else if thread.isDone {
                doneActions
            } else if canWrite {
                decision.dropsImages(into: images, takes)
            } else {
                decision
            }
            if let error = model.requestError {
                Text(error).font(.system(size: 13)).foregroundStyle(Theme.failure).accessibilityIdentifier("thread.error")
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.ground)
        .overlay(alignment: .top) { Divider() }
        .onChange(of: writing, initial: true) { _, now in
            if !now { draft.topic = nil } else if draft.topic == nil { draft.topic = model.topic(of: card) }
        }
    }

    private var decision: some View {
        VStack(alignment: .leading, spacing: 10) {
            if showsRecipient { recipient }
            if canWrite { ImageStrip(images: images) }
            if wide {
                HStack(alignment: .bottom, spacing: 10) {
                    if canWrite {
                        imageButton
                        field
                    }
                    if writing { sendButton } else { mainButton }
                }
            } else {
                if !writing { mainButton }
                if canWrite {
                    HStack(alignment: .bottom, spacing: 8) {
                        imageButton
                        field
                        if !changes { sendButton }
                    }
                    if writing, changes { HStack { Spacer(); sendButton } }
                }
            }
        }
    }

    private var field: some View {
        MessageField(prompt, text: Bindable(draft).text, lines: 1...6) { send() }
            .focused($focused)
            .disabled(draft.sending || images.sending)
            .pastesImages(into: images, focused: focused, takes)
            .padding(.horizontal, 4)
            .fieldWell(radius: 12)
            .accessibilityIdentifier("thread.field")
            .background {
                Button("") { focused = true }
                    .keyboardShortcut("r", modifiers: .command)
                    .opacity(0)
                    .accessibilityHidden(true)
            }
    }

    @ViewBuilder private var imageButton: some View {
        if takes != .nothing { ImageButton(images: images, takes: takes) }
    }

    /// A card without an agent is the Bot's.
    private var takes: BotTakes { model.agentID(of: card) == nil ? model.botTakes(on: model.hostRef(of: thread.id)) : .files }

    @ViewBuilder private var sendButton: some View {
        if changes {
            Button("Request Changes") { send() }
                .buttonStyle(FilledButtonStyle())
                .disabled(busy)
                .accessibilityIdentifier("thread.send")
        } else {
            SendButton(disabled: !writing || busy) { send() }.accessibilityIdentifier("thread.send")
        }
    }

    @ViewBuilder private var mainButton: some View {
        switch card {
        case .item(let item): ItemMainButton(item: item, fills: !wide, onDone: leave)
        case .plan:
            Button {
                Task { if await model.approvePlan(thread) { leave() } }
            } label: { Text(thread.plan?.answer ?? "Approve Plan").frame(maxWidth: wide ? nil : .infinity) }
                .buttonStyle(FilledButtonStyle())
                .keyboardShortcut(.return, modifiers: .command)
                .accessibilityIdentifier("plan.approve")
        case .agent, .task, .rest:
            if wide { sendButton }
        }
    }

    private var doneActions: some View {
        HStack(spacing: 10) {
            Button("New Task", systemImage: "plus") {
                leave()
                nav.leaveThread(.newTask(model.taskSeed(in: thread)))
            }
            .buttonStyle(FilledButtonStyle())
            .accessibilityIdentifier("thread.newtask")
            Button("Open Again") { Task { _ = await model.setThread(thread.id, done: false) } }
                .buttonStyle(QuietButtonStyle())
                .accessibilityIdentifier("thread.done")
        }
    }

    private var recipient: some View {
        (Text("To: ").foregroundStyle(Palette.textSecondary)
            + Text(model.title(of: card, in: thread)).foregroundStyle(Palette.text))
            .font(.system(size: 13))
            .lineLimit(1)
            .accessibilityIdentifier("thread.to")
    }

    private var images: ComposerImages { draft.images }
    private var writing: Bool { !draft.isEmpty }
    private var busy: Bool { draft.sending || images.busy }
    private var showsRecipient: Bool { canWrite && (writing || model.cards(of: thread).count > 1) }

    /// The text asks for changes in a review.
    private var changes: Bool { if case .item(let i) = card { i.closesTask } else { false } }

    private var canWrite: Bool {
        switch card {
        case .item(let i): i.canReply
        case .agent: false
        case .task: true
        case .plan, .rest: model.botPlace(of: thread) != nil
        }
    }

    private var prompt: String {
        switch card {
        case .item(let i): i.replyPrompt
        case .plan: "Tell the Bot what to change"
        case .task, .agent: "Message \(model.title(of: card, in: thread))"
        case .rest: "Write about this Thread"
        }
    }

    private func send() {
        let text = draft.line
        guard writing, !busy else { return }
        // The files may have been picked for another card.
        if let refusal = images.refusal(by: takes) { return images.error = refusal }
        Task {
            let recipient = model.agentID(of: card).map(ImageRecipient.task) ?? model.hostRef(of: thread.id).map(ImageRecipient.bot)
            let went = await draft.send {
                if let recipient, !images.isEmpty {
                    await images.send(text, to: recipient, model: model) { await model.tell($0, images: $1, about: card, in: thread) }
                } else {
                    await model.tell(text, about: card, in: thread)
                }
            }
            if went { leave() }
        }
    }
}

extension NextModel {
    func taskSeed(in thread: WorkThread) -> TaskSeed {
        TaskSeed(workspace: thread.workspace, host: hostRef(of: thread.id), thread: thread)
    }
}
