import MuxaV2
import SwiftUI

/// What the agent behind a Blocked item asks, and its choices, so the user
/// answers from the Inbox (ADR 0121). The user picks; muxa only sends it.
struct ItemWaiting: View {
    @Environment(NextModel.self) private var model
    @Environment(NextNavigation.self) private var nav
    let item: InboxItem
    var onDone: () -> Void
    @State private var chat: UInt32?

    var body: some View {
        if item.isWaiting, let terminal = model.terminals.first(where: { $0.id == item.terminal && $0.live }) {
            PromptCard(prompt: chat.flatMap { model.chatPrompts[$0] }, pick: { answer($0, terminal) },
                       openTerminal: {
                           nav.open(terminal)
                           nav.taskView = .terminal
                       })
                .padding(.horizontal, -10)
                .chatLink(terminal.id, chat: $chat)
        }
    }

    private func answer(_ input: String, _ terminal: MuxaV2.Terminal) {
        Task {
            await model.answer(input, to: terminal)
            if model.requestError == nil { onDone() }
        }
    }
}
