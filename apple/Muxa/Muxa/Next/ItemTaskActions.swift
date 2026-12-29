import MuxaV2
import SwiftUI

/// What an item can do with the Task or Routine behind it (ADR 0072):
/// Request changes or Reply, Retry, Open in Focus, Resume Task, Start Task and Make it a Task.
struct ItemTaskActions: View {
    @Environment(NextModel.self) private var model
    @Environment(NextNavigation.self) private var nav
    let item: InboxItem
    var onDone: () -> Void
    @State private var requesting = false
    @FocusState private var commentFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            // A phone is too narrow for the buttons in one row.
            ViewThatFits(in: .horizontal) {
                HStack { buttons }
                VStack(alignment: .leading) { buttons }
            }
            .buttonStyle(QuietButtonStyle())
            if requesting { commentField }
        }
        // An unsent comment shows again.
        .onChange(of: item.id, initial: true) { requesting = item.canReply && !line.isEmpty }
    }

    @ViewBuilder
    private var buttons: some View {
        if item.canReply {
            Button(item.replyTitle, systemImage: "text.bubble") {
                requesting.toggle()
                commentFocused = requesting
            }
            // ⌘R is Retry on a Failed item.
            .keyboardShortcut(item.canRetry ? nil : KeyboardShortcut("r", modifiers: .command))
            .accessibilityIdentifier("detail.requestchanges")
        }
        if item.canRetry {
            Button("Retry", systemImage: "arrow.clockwise") { Task { await act(.inboxRetry(item: item.id)) } }
                .keyboardShortcut("r", modifiers: .command)
                .accessibilityIdentifier("detail.retry")
        }
        if let t = liveTerminal {
            Button("Open in Focus", systemImage: "terminal") { nav.leaveThread(.open(t)) }
                .accessibilityIdentifier("detail.open")
        }
        if item.canResumeTask {
            Button("Resume Task", systemImage: "play") { Task { await resume() } }
                .accessibilityIdentifier("detail.resumetask")
        }
        if item.canStartTask {
            Button("Start Task", systemImage: "play") { nav.leaveThread(.newTask(seed)) }
                .accessibilityIdentifier("detail.starttask")
        }
        if item.canMakeTask {
            Button("Make it a Task", systemImage: "play") { nav.leaveThread(.newTask(seed)) }
                .accessibilityIdentifier("detail.maketask")
        }
    }

    /// The Start Task sheet, prefilled from the item.
    private var seed: TaskSeed {
        TaskSeed(title: item.title, goal: item.taskGoal, workspace: item.workspace, host: model.hostRef(of: item.id))
    }

    private var liveTerminal: MuxaV2.Terminal? {
        guard let id = item.terminal else { return nil }
        return model.terminals.first { $0.id == id && $0.live }
    }

    /// One line only: several lines go as a bracketed paste, which no probe has
    /// confirmed for the agents yet (ADR 0072 decision 3).
    private var commentField: some View {
        HStack {
            TextField(item.replyPrompt, text: Bindable(draft).text)
                .focused($commentFocused)
                .submitOnReturn { Task { await requestChanges() } }
                .fieldWell(radius: 10)
                .accessibilityIdentifier("detail.comment")
            Button("Send") { Task { await requestChanges() } }
                .buttonStyle(FilledButtonStyle())
                .disabled(line.isEmpty)
                .accessibilityIdentifier("detail.send")
        }
    }

    private var draft: MessageDraft { model.drafts[.item(item.id)] }

    private var line: String {
        draft.text.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
    }

    private func requestChanges() async {
        guard !line.isEmpty else { return }
        let went = await draft.send {
            await act(.inboxRequestChanges(item: item.id, comment: line))
            return model.requestError == nil
        }
        if went { requesting = false }
    }

    private func resume() async {
        guard let t = await model.resumeTask(item) else { return }
        if model.requestError == nil { onDone() }
        nav.leaveThread(.open(t))
    }

    private func act(_ r: V2Request) async {
        await model.inbox(r)
        if model.requestError == nil { onDone() }
    }
}
