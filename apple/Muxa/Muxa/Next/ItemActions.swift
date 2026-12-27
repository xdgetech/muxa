import MuxaV2
import SwiftUI

/// An item's own buttons, with their keys: Approve or Done, Later, and Delete. Its
/// pane and its Thread's page share them; `ItemTaskActions` has those of its Task.
struct ItemActions: View {
    @Environment(NextModel.self) private var model
    let item: InboxItem
    /// False for a Done item: only Reopen.
    let live: Bool
    /// Off for all but one item where a page shows several.
    var keys = true
    var showsThread = true
    var onDone: () -> Void = {}
    /// The server's reason not to remove a worktree, until the user decides.
    @State private var wouldLoseWork: String?
    /// A protected item the user asked to delete, until they confirm.
    @State private var deleting: InboxItem?

    var body: some View {
        buttons
            .dialog("Remove the worktree anyway?", isPresented: losingWork, message: wouldLoseWork,
                    actions: [DialogAction("Remove Anyway", role: .destructive, id: "detail.force") {
                        Task { await approve(force: true) }
                    }])
            .protectedDelete($deleting) { item in Task { await act(.inboxDelete(item: item.id)) } }
    }

    private var losingWork: Binding<Bool> {
        Binding(get: { wouldLoseWork != nil }, set: { if !$0 { wouldLoseWork = nil } })
    }

    @ViewBuilder
    private var buttons: some View {
        if !live {
            HStack {
                Button("Reopen", systemImage: "arrow.uturn.backward") { Task { await model.inbox(.inboxReopen(item: item.id)) } }
                    .buttonStyle(QuietButtonStyle())
                Spacer()
                more
            }
        } else {
            HStack {
                let plan = model.planToAnswer(item)
                Button(plan?.plan?.answer ?? (item.closesTask ? "Approve" : "Done")) {
                    Task {
                        if let plan {
                            if await model.approvePlan(plan) { onDone() }
                        } else if item.closesTask { await approve(force: false) } else { await done() }
                    }
                }
                .buttonStyle(FilledButtonStyle())
                .keyboardShortcut(keys ? KeyboardShortcut(.return, modifiers: .command) : nil)
                .accessibilityIdentifier("detail.main")
                later
                if item.closesTask || plan != nil {
                    Button("Done", systemImage: "checkmark") { Task { await done() } }
                        .buttonStyle(QuietButtonStyle())
                        .accessibilityIdentifier("detail.done")
                }
                Spacer()
                more
            }
            .background { if keys { hiddenKeys } }
        }
    }

    private var more: some View {
        Menu {
            if showsThread, let t = item.terminal { ThreadButton(terminal: t) }
            ItemProtectButton(item: item)
            Button("Delete", role: .destructive) {
                if item.protected != nil { deleting = item } else { Task { await act(.inboxDelete(item: item.id)) } }
            }
            .accessibilityIdentifier("detail.delete")
        } label: {
            Image(systemName: "ellipsis").accessibilityLabel("More")
        }
        .buttonStyle(RaisedIconStyle(round: true))
        .accessibilityIdentifier("detail.more")
    }

    /// Moves the item to the bottom of the Inbox (ADR 0096).
    private var later: some View {
        Button("Later", systemImage: "text.line.last.and.arrowtriangle.forward") {
            Task { await act(.inboxLater(item: item.id)) }
        }
        .buttonStyle(QuietButtonStyle())
        .accessibilityIdentifier("detail.later")
    }

    /// `⌘L`: Later. `⌘⌫`: Done.
    private var hiddenKeys: some View {
        Group {
            Button("") { Task { await act(.inboxLater(item: item.id)) } }
                .keyboardShortcut("l", modifiers: .command)
            Button("") { Task { await done() } }
                .keyboardShortcut(.delete, modifiers: .command)
        }
        .opacity(0)
        .accessibilityHidden(true)
    }

    private func done() async { await act(.inboxDone(item: item.id)) }

    private func act(_ r: V2Request) async {
        await model.inbox(r)
        if model.requestError == nil { onDone() }
    }

    private func approve(force: Bool) async {
        if let message = await model.approve(item.id, force: force) {
            wouldLoseWork = message
        } else if model.requestError == nil {
            onDone()
        }
    }
}
