import MuxaV2
import SwiftUI

/// What waits for the user in a Thread, first on its page: each item with the actions
/// it has in the Inbox, and each agent that asks.
struct ThreadWaiting: View {
    @Environment(NextModel.self) private var model
    let thread: WorkThread
    let waits: ThreadWaits

    var body: some View {
        if waits.count > 0 {
            VStack(alignment: .leading, spacing: 10) {
                Text(waits.count == 1 ? "Waits for you" : "\(waits.count) things wait for you")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(TaskState.needsYou.color)
                    .accessibilityIdentifier("thread.waits")
                ForEach(waits.agents) { t in
                    VStack(alignment: .leading, spacing: 8) {
                        Text(taskTitle(t.id) ?? t.title).font(.system(size: 13)).foregroundStyle(Palette.textSecondary)
                        AgentPrompt(terminal: t)
                    }
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("thread.asks.\(t.id)")
                }
                ForEach(waits.items) { item in
                    ThreadWaitingItem(item: item, from: source(item), alone: waits.count == 1,
                                      keys: item.id == waits.items.first?.id)
                }
            }
        }
    }

    /// Whose item it is: a Task's, or the Bot's with the plan.
    private func source(_ item: InboxItem) -> String {
        item.terminal.flatMap(taskTitle) ?? "Workspace Bot"
    }

    private func taskTitle(_ terminal: String) -> String? {
        thread.tasks.first { $0.terminal == terminal }?.title
    }
}

private struct ThreadWaitingItem: View {
    @Environment(NextModel.self) private var model
    let item: InboxItem
    let from: String
    /// The only thing that waits shows all of it; else a tap does, so every item's actions stay in view.
    let alone: Bool
    let keys: Bool
    @State private var open = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                KindChip(kind: item.kind, waiting: item.isWaiting)
                Text(from).lineLimit(1).accessibilityIdentifier("thread.wait.\(item.id).task")
                Spacer(minLength: 0)
                if !alone {
                    Button(open ? "Less" : "Details") { open.toggle() }
                        .buttonStyle(.plain)
                        .foregroundStyle(Palette.accent)
                        .accessibilityIdentifier("thread.wait.\(item.id).details")
                }
            }
            .font(.system(size: 13))
            .foregroundStyle(Palette.textSecondary)
            Text(item.title).font(.system(size: 16, weight: .semibold)).foregroundStyle(Palette.text)
            if !full, let note { Text(note).font(.system(size: 14)).foregroundStyle(Palette.text).lineLimit(2) }
            ItemWaiting(item: item, onDone: {})
            // Above the report, which can be long.
            ItemActions(item: item, live: true, keys: keys, showsThread: false)
            ItemTaskActions(item: item, keys: keys, onDone: {})
            if full {
                if let note { MarkdownText(text: note).accessibilityIdentifier("detail.note") }
                ItemFiles(item: item)
                ItemSources(item: item)
                ItemAssist(item: item, live: true, onDone: {})
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .card(radius: 12, border: true)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("thread.wait.\(item.id)")
    }

    private var full: Bool { alone || open }

    /// The plan below says it with its steps.
    private var note: String? { model.planToAnswer(item) == nil ? item.note : nil }
}
