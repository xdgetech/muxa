import MuxaV2
import SwiftUI

/// The wide pane: what the item asks, and its actions.
struct InboxItemPane: View {
    @Environment(NextModel.self) private var model
    let item: InboxItem
    /// Where the item stands in the user's order, from 1; nil when done.
    let position: Int?
    var onDone: () -> Void = {}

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
                ItemActions(item: item, live: position != nil, onDone: onDone)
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
}
