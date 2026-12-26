import MuxaV2
import SwiftUI

/// A line to the Workspace's Bot (ADR 0127), about `thread` when it has one.
/// Its menu has the Bot's chat and New Task. On a host without Workspace Bots
/// only New Task is there.
struct BotMessageField: View {
    @Environment(NextModel.self) private var model
    @Environment(NextNavigation.self) private var nav
    let place: WorkspaceBotPlace
    var thread: WorkThread?
    @State private var text = ""
    @State private var sending = false
    @State private var sent = false
    @State private var error: String?

    var body: some View {
        if model.workspaceBotPlaces.contains(place) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    menu
                    TextField(thread == nil ? "Write what you want done" : "Write about this Thread", text: $text, axis: .vertical)
                        .lineLimit(1...6)
                        .textFieldStyle(.plain)
                        .returnSends($text) { send() }
                        .padding(.horizontal, 4)
                        .fieldWell(radius: 12)
                        .accessibilityIdentifier("\(part).field")
                    SendButton(disabled: line.isEmpty || sending, action: send).accessibilityIdentifier("\(part).send")
                }
                if sent {
                    HStack(spacing: 10) {
                        Text("The Bot has your message.").foregroundStyle(Palette.textSecondary)
                        Button("Open Chat", action: openChat).accessibilityIdentifier("\(part).chat")
                    }
                    .font(.system(size: 13))
                }
                if let error {
                    Text(error).font(.system(size: 13)).foregroundStyle(Theme.failure).accessibilityIdentifier("\(part).error")
                }
            }
        } else {
            Button("New Task", systemImage: "plus", action: newTask)
                .buttonStyle(QuietButtonStyle())
                .disabled(!model.isConnected)
                .accessibilityIdentifier(newTaskID)
        }
    }

    private var menu: some View {
        Menu {
            Button("Open the Bot's Chat", systemImage: "bubble.left.and.text.bubble.right", action: openChat)
                .accessibilityIdentifier("\(part).openchat")
            Button("New Task", systemImage: "plus", action: newTask).accessibilityIdentifier(newTaskID)
        } label: {
            Image(systemName: "plus").frame(minWidth: minTouch, minHeight: minTouch).contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .foregroundStyle(Palette.textSecondary)
        .fixedSize()
        .accessibilityLabel("More")
        .accessibilityIdentifier("\(part).more")
    }

    /// Names the field's parts: a tablet shows Work's and a Thread's together.
    private var part: String { thread == nil ? "work" : "thread" }
    private var newTaskID: String { thread == nil ? "home.newtask" : "thread.newtask" }
    private var line: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func newTask() {
        nav.leaveThread(.newTask(TaskSeed(workspace: place.workspace, host: place.host, thread: thread)))
    }

    private func openChat() {
        nav.leaveThread(.workspaceBot(WorkspaceBotLink(place: place, thread: thread?.id)))
    }

    private func send() {
        let message = line
        guard !message.isEmpty, !sending else { return }
        sending = true
        error = nil
        Task {
            defer { sending = false }
            sent = await model.tellWorkspaceBot(message, in: place, thread: thread?.id)
            if sent { text = "" } else { error = model.requestError ?? "The message was not sent." }
        }
    }
}
