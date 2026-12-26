import MuxaV2
import SwiftUI

/// The wide pane: what the item asks, and its actions with their keys.
struct InboxItemPane: View {
    @Environment(NextModel.self) private var model
    let item: InboxItem
    /// Where the item stands in the user's order, from 1; nil when done.
    let position: Int?
    var onDone: () -> Void = {}
    /// The server's reason not to remove a worktree, until the user decides.
    @State private var wouldLoseWork: String?
    /// A protected item the user asked to delete, until they confirm.
    @State private var deleting: InboxItem?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                header
                Text(item.title).font(.title2.weight(.semibold))
                    .foregroundStyle(Palette.text)
                    .textSelection(.enabled)
                    .accessibilityIdentifier("detail.title")
                ItemCreatedLine(item: item).font(.system(size: 12.5))
                ItemProtectedLine(item: item).font(.system(size: 12.5))
                // The plan below says it with its steps.
                if let note = item.note, model.planToAnswer(item) == nil {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("Summary").font(.system(size: 13)).foregroundStyle(Palette.textSecondary)
                            Spacer()
                            NoteCopyButtons(title: item.title, note: note).padding(.vertical, -12)
                        }
                        // Above the note, which the buttons' 44 pt targets overlap.
                        .zIndex(1)
                        MarkdownText(text: note).accessibilityIdentifier("detail.note")
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .card(radius: 12, border: true)
                }
                if position != nil { ItemWaiting(item: item, onDone: onDone) }
                ItemPlan(item: item)
                ItemFiles(item: item)
                ItemSources(item: item)
                ItemAssist(item: item, live: position != nil, onDone: onDone)
                actions
                if position != nil { ItemTaskActions(item: item, onDone: onDone) }
                if let error = model.requestError {
                    Text(error).font(.callout).foregroundStyle(Palette.late)
                        .accessibilityIdentifier("detail.error")
                }
            }
            .padding()
            .frame(maxWidth: 760, alignment: .leading)
        }
        .background(Palette.ground)
        .navigationTitle(item.kind.title)
        .inlineTitle()
        .dialog("Remove the worktree anyway?", isPresented: losingWork, message: wouldLoseWork,
                actions: [DialogAction("Remove Anyway", role: .destructive, id: "detail.force") {
                    Task { await approve(force: true) }
                }])
        .protectedDelete($deleting) { item in Task { await act(.inboxDelete(item: item.id)) } }
    }

    private var losingWork: Binding<Bool> {
        Binding(get: { wouldLoseWork != nil }, set: { if !$0 { wouldLoseWork = nil } })
    }

    private var header: some View {
        HStack(spacing: 10) {
            KindChip(kind: item.kind, waiting: item.isWaiting)
            if let category = item.category { DetailCategoryChip(label: category) }
            if let position { Text("#\(position)") }
            if let bot = item.bot { BotChip(bot: bot) }
            Text(item.origin).lineLimit(1)
            ItemMarks(item: item)
            if let due = item.due { DueLabel(due: due) }
        }
        .font(.system(size: 12.5))
        .foregroundStyle(Palette.textSecondary)
    }

    @ViewBuilder
    private var actions: some View {
        if position == nil {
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
                .keyboardShortcut(.return, modifiers: .command)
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
            .background { hiddenKeys }
        }
    }

    private var more: some View {
        Menu {
            if let t = item.terminal { ThreadButton(terminal: t) }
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
