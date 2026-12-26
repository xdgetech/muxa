import MuxaV2
import SwiftUI

extension ItemKind {
    var title: String {
        switch self {
        case .review: "Review"
        case .reply: "Reply"
        case .decide: "Decide"
        case .read: "Read"
        case .todo: "To do"
        case .failed: "Failed"
        }
    }
}

extension InboxItem {
    /// A Task's Review, or the one of a finished plan: Approve closes the Task, or every Task of the Thread (ADR 0072, 0125).
    var closesTask: Bool { kind == .review && (terminal != nil || thread != nil) }

    /// Made by a Task: its agent takes a reply, also after it ended or paused (ADR 0122).
    /// A waiting one is answered with its own choices instead.
    var canReply: Bool { (terminal != nil || thread != nil) && !isWaiting }

    /// Its agent waits on the user now (ADR 0121).
    var isWaiting: Bool { waiting == true }

    var replyTitle: String { closesTask ? "Request Changes" : "Reply" }

    var replyPrompt: String {
        // A plan's item goes to its Workspace Bot (ADR 0125).
        if thread != nil { return closesTask ? "What should change?" : "Tell the Bot what to change" }
        return closesTask ? "What should the agent change?" : "Reply to the agent"
    }

    /// A Failed item that knows what made it can run that again.
    var canRetry: Bool { kind == .failed && (terminal != nil || routine != nil) }

    /// Work the user may hand to a new Task. A Task of muxa v1 resumes instead.
    var canStartTask: Bool { [.reply, .decide, .todo].contains(kind) && place == nil && !isWaiting && thread == nil }

    /// A Task of muxa v1: its agent starts again in the place it worked.
    var canResumeTask: Bool { place != nil }

    /// The resumed Task's title: the item's, without `Resume: `.
    var resumeTitle: String {
        let prefix = "Resume: "
        return title.hasPrefix(prefix) ? String(title.dropFirst(prefix.count)) : title
    }

    /// Something to read the user may turn into work (docs/next.md, Make it a Task).
    var canMakeTask: Bool { kind == .read }

    /// How long ago it was created at `now`: `5m`, `yesterday`.
    func age(at now: Date) -> String {
        ItemAge.short(created: created, now: Int64(now.timeIntervalSince1970))
    }

    /// Where the item came from: `pr-watch · Routine · scan`, `Personal · captured`.
    var origin: String {
        if let routine { return [bot, "Routine · \(routine.name)"].compactMap { $0 }.joined(separator: " · ") }
        let from = switch source {
        case "task": "Task"
        case "routine": "Routine"
        case "v1": "muxa v1"
        default: "captured"
        }
        return [workspace, from].compactMap { $0 }.joined(separator: " · ")
    }
}

/// A due date: `today`, a weekday within the week, or the date. Red once it has passed.
struct DueLabel: View {
    let due: String

    var body: some View {
        let today = NextModel.today()
        let overdue = due < today
        Text(Self.short(due, today: today))
            .foregroundStyle(overdue ? Palette.late : Palette.textSecondary)
            .accessibilityLabel(overdue ? "Overdue \(due)" : "Due \(due)")
    }

    static func short(_ due: String, today: String, calendar: Calendar = .current) -> String {
        if due == today { return "today" }
        let parse = DateFormatter()
        parse.calendar = calendar
        parse.dateFormat = "yyyy-MM-dd"
        guard let date = parse.date(from: due), let now = parse.date(from: today) else { return due }
        let days = calendar.dateComponents([.day], from: now, to: date).day ?? 0
        let format = DateFormatter()
        format.calendar = calendar
        format.setLocalizedDateFormatFromTemplate(days > 0 && days < 7 ? "EEE" : "MMMd")
        return format.string(from: date)
    }
}

/// How long ago the item was created, as one short token; it updates each minute.
struct ItemAgeLabel: View {
    let created: Int64

    var body: some View {
        TimelineView(.everyMinute) { context in
            Text(ItemAge.short(created: created, now: Int64(context.date.timeIntervalSince1970)))
                .lineLimit(1)
                .fixedSize()
                .accessibilityLabel("Created \(ItemAge.full(created: created))")
        }
    }
}

/// The detail's line with the date and time the item was created.
struct ItemCreatedLine: View {
    let item: InboxItem

    var body: some View {
        Text("Created \(ItemAge.full(created: item.created))")
            .foregroundStyle(Palette.textSecondary)
            .accessibilityIdentifier("detail.created")
    }
}

/// An Inbox item as the mocks show it: the kind's chip, the title, where it
/// came from, its age and when it is due. The list around it draws the card.
struct ItemRow: View {
    let item: InboxItem

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            ItemLeadColumn(item: item).padding(.top, 1)
            VStack(alignment: .leading, spacing: 3) {
                Text(item.title)
                    .font(.system(size: 15))
                    .foregroundStyle(Palette.text)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                HStack(spacing: 6) {
                    Text(item.origin).lineLimit(1)
                    RowHostMark(id: item.id)
                    ItemMarks(item: item)
                    Text("·")
                    ItemAgeLabel(created: item.created)
                    Spacer(minLength: 0)
                    if let due = item.due { DueLabel(due: due) }
                }
                .font(.system(size: 12.5))
                .foregroundStyle(Palette.textSecondary)
            }
        }
        .frame(minHeight: minTouch)
        .staleDimmed(item.id)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("item.\(item.id)")
    }
}

/// An item row in its card; picked rows are lighter.
struct ItemCard: View {
    let item: InboxItem
    var picked = false

    var body: some View {
        ItemRow(item: item)
            .padding(12)
            .background(picked ? Palette.rowSelected : Palette.card, in: RoundedRectangle(cornerRadius: 14))
            .contentShape(RoundedRectangle(cornerRadius: 14))
            .contextMenu { ItemProtectButton(item: item) }
    }
}

/// Done and Later on an item's swipe, as the mocks color them.
struct ItemSwipeActions: View {
    @Environment(NextModel.self) private var model
    let item: InboxItem

    var body: some View {
        Button("Done", systemImage: "checkmark") { Task { await model.inbox(.inboxDone(item: item.id)) } }
            .tint(Palette.swipeDone)
        Button("Later", systemImage: "text.line.last.and.arrowtriangle.forward") {
            Task { await model.inbox(.inboxLater(item: item.id)) }
        }
        .tint(Palette.swipeLater)
    }
}
