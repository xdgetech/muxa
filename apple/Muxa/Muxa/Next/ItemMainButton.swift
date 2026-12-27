import MuxaV2
import SwiftUI

/// The one thing an item asks for: Approve, Approve Plan, Retry or Done. Its pane
/// and its Thread's page share it.
struct ItemMainButton: View {
    @Environment(NextModel.self) private var model
    let item: InboxItem
    /// As wide as the place allows, and Retry for a failure: a Thread's page.
    var fills = false
    var retries = true
    var onDone: () -> Void = {}
    /// The server's reason not to remove a worktree, until the user decides.
    @State private var wouldLoseWork: String?

    var body: some View {
        let plan = model.planToAnswer(item)
        let retry = retries && item.canRetry
        Button {
            Task {
                if let plan {
                    if await model.approvePlan(plan) { onDone() }
                } else if item.closesTask {
                    await approve(force: false)
                } else if await model.act(retry ? .inboxRetry(item: item.id) : .inboxDone(item: item.id)) {
                    onDone()
                }
            }
        } label: {
            Text(plan?.plan?.answer ?? (item.closesTask ? "Approve" : retry ? "Retry" : "Done"))
                .frame(maxWidth: fills ? .infinity : nil)
        }
        .buttonStyle(FilledButtonStyle())
        .keyboardShortcut(.return, modifiers: .command)
        .accessibilityIdentifier(retry ? "detail.retry" : "detail.main")
        .dialog("Remove the worktree anyway?", isPresented: losingWork, message: wouldLoseWork,
                actions: [DialogAction("Remove Anyway", role: .destructive, id: "detail.force") {
                    Task { await approve(force: true) }
                }])
    }

    private var losingWork: Binding<Bool> {
        Binding(get: { wouldLoseWork != nil }, set: { if !$0 { wouldLoseWork = nil } })
    }

    private func approve(force: Bool) async {
        if let message = await model.approve(item.id, force: force) {
            wouldLoseWork = message
        } else if model.requestError == nil {
            onDone()
        }
    }
}

/// What else the user can do with an item. On its Thread's page it also has the
/// actions the item's pane shows as buttons.
struct ItemMoreMenu: View {
    @Environment(NextModel.self) private var model
    @Environment(NextNavigation.self) private var nav
    let item: InboxItem
    var inThread = false
    var onDone: () -> Void = {}
    /// A protected item the user asked to delete, until they confirm.
    @State private var deleting: InboxItem?

    var body: some View {
        Menu {
            if inThread {
                if let t = model.terminals.first(where: { $0.id == item.terminal && $0.live }) {
                    Button("Open in Focus", systemImage: "terminal") { nav.leaveThread(.open(t)) }
                        .accessibilityIdentifier("detail.open")
                }
                Button("Later", systemImage: "text.line.last.and.arrowtriangle.forward") { act(.inboxLater(item: item.id)) }
                    .accessibilityIdentifier("detail.later")
                Button("Done", systemImage: "checkmark") { act(.inboxDone(item: item.id)) }
                    .accessibilityIdentifier("detail.done")
            } else if let t = item.terminal {
                ThreadButton(terminal: t)
            }
            ItemProtectButton(item: item)
            Button("Delete", role: .destructive) {
                if item.protected != nil { deleting = item } else { act(.inboxDelete(item: item.id)) }
            }
            .accessibilityIdentifier("detail.delete")
        } label: {
            Image(systemName: "ellipsis").accessibilityLabel("More")
        }
        .buttonStyle(RaisedIconStyle(round: true))
        .accessibilityIdentifier("detail.more")
        .protectedDelete($deleting) { item in act(.inboxDelete(item: item.id)) }
    }

    private func act(_ r: V2Request) {
        Task { if await model.act(r) { onDone() } }
    }
}
