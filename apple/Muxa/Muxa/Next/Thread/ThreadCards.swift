import MuxaV2
import SwiftUI

/// What happened last in a Thread, in the agent's own words, or each thing that
/// waits for the user. The picked card shows whole; the page's field is about it.
struct ThreadCards: View {
    let thread: WorkThread
    let cards: [ThreadTopic]
    let record: ThreadRecord?
    let picked: ThreadTopic
    var waits: Int
    var pick: (ThreadTopic) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(heading)
                    .font(.system(size: 13, weight: waits > 0 ? .semibold : .regular))
                    .foregroundStyle(waits > 0 ? TaskState.needsYou.color : Palette.textSecondary)
                    .accessibilityIdentifier(waits > 0 ? "thread.waits" : "thread.last")
                Spacer()
            }
            ForEach(cards) { card in
                if card.id == picked.id {
                    ThreadCardView(thread: thread, card: card, record: record, several: cards.count > 1)
                } else {
                    ThreadCardRow(thread: thread, card: card) { pick(card) }
                }
            }
        }
    }

    private var heading: String {
        switch waits {
        case 0: "What happened last"
        case 1: "Waits for you"
        default: "\(waits) things wait for you"
        }
    }
}

/// A card the user did not pick, on a few lines.
private struct ThreadCardRow: View {
    @Environment(NextModel.self) private var model
    let thread: WorkThread
    let card: ThreadTopic
    let pick: () -> Void

    var body: some View {
        Button(action: pick) {
            VStack(alignment: .leading, spacing: 6) {
                ThreadCardSource(thread: thread, card: card)
                if case .item(let i) = card {
                    Text(i.title).font(.system(size: 15, weight: .medium)).foregroundStyle(Palette.text)
                    if let note = i.note { Text(note).font(.system(size: 14)).foregroundStyle(Palette.textSecondary).lineLimit(1) }
                }
            }
            .multilineTextAlignment(.leading)
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .card(radius: 12, border: true)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("thread.wait.\(card.id)")
    }
}

/// The chip and whose card it is.
private struct ThreadCardSource: View {
    @Environment(NextModel.self) private var model
    let thread: WorkThread
    let card: ThreadTopic

    var body: some View {
        HStack(spacing: 8) {
            switch card {
            case .item(let i): KindChip(kind: i.kind, waiting: i.isWaiting)
            case .agent: KindChip(kind: .decide, waiting: true)
            case .plan: StateDot(color: TaskState.needsYou.color)
            case .task(let t): StateDot(color: state(t)?.color ?? Palette.textTertiary)
            case .rest: StateDot(color: thread.isDone ? TaskState.done.color : Palette.textTertiary)
            }
            Text(from).lineLimit(1).accessibilityIdentifier("thread.wait.\(card.id).task")
        }
        .font(.system(size: 13))
        .foregroundStyle(Palette.textSecondary)
    }

    private func state(_ t: ThreadTask) -> TaskState? { model.focusTasks.first { $0.id == t.terminal }.map(model.taskState) }

    private var from: String {
        switch card {
        case .task(let t): "\(t.title) · \(state(t)?.title.lowercased() ?? "ended")"
        case .rest where thread.isDone: "Done"
        default: model.title(of: card, in: thread)
        }
    }
}

private struct ThreadCardView: View {
    @Environment(NextModel.self) private var model
    let thread: WorkThread
    let card: ThreadTopic
    let record: ThreadRecord?
    let several: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                ThreadCardSource(thread: thread, card: card)
                Spacer(minLength: 0)
                if case .item(let i) = card { ItemMoreMenu(item: i, inThread: true) }
            }
            content
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .card(radius: 12, border: true)
        .overlay { if several { RoundedRectangle(cornerRadius: 12).stroke(Palette.accent) } }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("thread.wait.\(card.id)")
    }

    @ViewBuilder private var content: some View {
        switch card {
        case .item(let item):
            Text(item.title).font(.system(size: 16, weight: .semibold)).foregroundStyle(Palette.text)
            if model.planToAnswer(item) != nil {
                plan
            } else if item.isWaiting, let agent = model.asking(card) {
                LastReply(terminal: agent.id, fallback: item.note)
            } else if let note = item.note {
                LongText(text: note).id(note).accessibilityIdentifier("detail.note")
            }
        case .agent(let t): LastReply(terminal: t.id, fallback: record?.lastWord(of: t.id)?.text)
        case .plan: plan
        case .task(let t):
            if model.terminals.contains(where: { $0.id == t.terminal && $0.live }) {
                LastReply(terminal: t.terminal, fallback: record?.lastWord(of: t.terminal)?.text).id(t.terminal)
            } else {
                word(record?.lastWord(of: t.terminal)?.text)
            }
        case .rest: word(record?.lastWord()?.text)
        }
    }

    @ViewBuilder private var plan: some View {
        if let plan = thread.plan {
            PlanSteps(plan: plan)
            Button("Stop Plan") { Task { _ = await model.stopPlan(thread.id) } }
                .buttonStyle(QuietButtonStyle())
                .accessibilityIdentifier("plan.stop")
        }
    }

    @ViewBuilder private func word(_ text: String?) -> some View {
        if let text {
            LongText(text: text).id(text).accessibilityIdentifier("thread.word")
        } else if record != nil {
            Text("Nothing to report yet.").font(.system(size: 14)).foregroundStyle(Palette.textSecondary)
        }
    }
}

/// The last thing a live agent said, from its conversation; it follows the agent.
private struct LastReply: View {
    @Environment(NextModel.self) private var model
    let terminal: String
    /// Until the conversation is here, or when the agent said nothing.
    let fallback: String?
    @State private var chat: UInt32?

    var body: some View {
        // A stack, so the link stays while there is no text.
        VStack(alignment: .leading, spacing: 0) {
            if let text = reply ?? fallback {
                LongText(text: text).accessibilityIdentifier("thread.word")
            } else {
                Text("No reply yet.").font(.system(size: 14)).foregroundStyle(Palette.textSecondary)
            }
        }
        .chatLink(terminal, chat: $chat)
    }

    private var reply: String? {
        chat.flatMap { model.chats[$0] }?.last { $0.kind == "assistant" && $0.text?.isEmpty == false }?.text
    }
}

/// Markdown that starts cut, so what comes after it stays in reach.
private struct LongText: View {
    let text: String
    @State private var height: CGFloat = 0
    @State private var open = false
    private let limit: CGFloat = 260

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            MarkdownText(text: text, lineBreaks: true)
                .fixedSize(horizontal: false, vertical: true)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
                .frame(maxHeight: open || height <= limit ? nil : limit, alignment: .top)
                .clipped()
            if height > limit {
                Button(open ? "Show Less" : "Read All") { open.toggle() }
                    .buttonStyle(.plain)
                    .foregroundStyle(Palette.accent)
                    .accessibilityIdentifier("thread.readall")
            }
        }
    }
}
