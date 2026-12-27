import MuxaV2
import SwiftUI

/// An item's own buttons, with their keys: Approve or Done, Later, and Delete.
/// `ItemTaskActions` has those of its Task.
struct ItemActions: View {
    @Environment(NextModel.self) private var model
    let item: InboxItem
    /// False for a Done item: only Reopen.
    let live: Bool
    var onDone: () -> Void = {}

    var body: some View {
        if !live {
            HStack {
                Button("Reopen", systemImage: "arrow.uturn.backward") { Task { await model.inbox(.inboxReopen(item: item.id)) } }
                    .buttonStyle(QuietButtonStyle())
                Spacer()
                ItemMoreMenu(item: item, onDone: onDone)
            }
        } else {
            HStack {
                ItemMainButton(item: item, retries: false, onDone: onDone)
                later
                if item.closesTask || model.planToAnswer(item) != nil {
                    Button("Done", systemImage: "checkmark") { act(.inboxDone(item: item.id)) }
                        .buttonStyle(QuietButtonStyle())
                        .accessibilityIdentifier("detail.done")
                }
                Spacer()
                ItemMoreMenu(item: item, onDone: onDone)
            }
            .background { hiddenKeys }
        }
    }

    /// Moves the item to the bottom of the Inbox (ADR 0096).
    private var later: some View {
        Button("Later", systemImage: "text.line.last.and.arrowtriangle.forward") { act(.inboxLater(item: item.id)) }
            .buttonStyle(QuietButtonStyle())
            .accessibilityIdentifier("detail.later")
    }

    /// `⌘L`: Later. `⌘⌫`: Done.
    private var hiddenKeys: some View {
        Group {
            Button("") { act(.inboxLater(item: item.id)) }
                .keyboardShortcut("l", modifiers: .command)
            Button("") { act(.inboxDone(item: item.id)) }
                .keyboardShortcut(.delete, modifiers: .command)
        }
        .opacity(0)
        .accessibilityHidden(true)
    }

    private func act(_ r: V2Request) {
        Task { if await model.act(r) { onDone() } }
    }
}
