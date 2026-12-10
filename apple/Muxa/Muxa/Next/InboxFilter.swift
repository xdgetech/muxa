import MuxaV2
import SwiftUI

/// One category of Inbox items, or the items with none (ADR 0118).
enum InboxCategory: Hashable {
    case label(String)
    case none

    func contains(_ item: InboxItem) -> Bool {
        switch self {
        case let .label(c): item.category == c
        case .none: item.category == nil
        }
    }

    var title: String {
        switch self {
        case let .label(c): c
        case .none: "No Category"
        }
    }

    var id: String {
        switch self {
        case let .label(c): c
        case .none: "none"
        }
    }

    var tint: Color? {
        switch self {
        case let .label(c): CategoryColors.of(c)
        case .none: nil
        }
    }

    /// The labels the items carry, sorted.
    static func labels(in items: [InboxItem]) -> [String] {
        Array(Set(items.compactMap(\.category))).sorted()
    }

    /// Each label, then No Category; none while no item has a category,
    /// except `picked`, which stays so it can be cleared.
    static func options(in items: [InboxItem], picked: InboxCategory?) -> [InboxCategory] {
        let labels = labels(in: items)
        guard !labels.isEmpty else { return picked.map { [$0] } ?? [] }
        let all = labels.map(InboxCategory.label) + [.none]
        return picked.map { all.contains($0) ? all : all + [$0] } ?? all
    }
}

/// Which Inbox items show: a kind, a Workspace, a category and Done.
struct InboxFilter: Equatable {
    var kind: ItemKind?
    var workspace: String?
    var category: InboxCategory?
    var showDone = false

    /// Dragging reorders only the whole list: a filtered one has gaps.
    var isActive: Bool { kind != nil || workspace != nil || category != nil }

    /// The menu's own filters; the category shows on its bar.
    var menuIsOn: Bool { kind != nil || workspace != nil || showDone }

    /// `Inbox · News` while a category is picked.
    var title: String { category.map { "Inbox · \($0.title)" } ?? "Inbox" }

    /// What an empty list says.
    func emptyText(inboxEmpty: Bool) -> String {
        if inboxEmpty { return "Nothing to do." }
        if let category, kind == nil, workspace == nil { return "Nothing in \(category.title)." }
        return "Nothing matches the filter."
    }

    /// Open or done items that pass the filter.
    func apply(_ items: [InboxItem]) -> [InboxItem] {
        items.filter { item in
            (kind == nil || item.kind == kind) && (workspace == nil || item.workspace == workspace)
                && (category?.contains(item) ?? true)
        }
    }

    /// The item to show after the filter changed: `id` while it still shows,
    /// else the first item that does.
    func selection(keeping id: String?, in inbox: Inbox) -> String? {
        let shown = apply(inbox.items) + (showDone ? apply(inbox.done) : [])
        if let id, shown.contains(where: { $0.id == id }) { return id }
        return shown.first?.id
    }

    /// The item to show after `id` leaves the list.
    func next(after id: String, in visible: [InboxItem]) -> String? {
        guard let at = visible.firstIndex(where: { $0.id == id }) else { return nil }
        return visible.indices.contains(at + 1) ? visible[at + 1].id : (at > 0 ? visible[at - 1].id : nil)
    }
}

/// The filter and the ids it shows, so one `onChange` tells a new filter
/// from items that left the list.
struct InboxListState: Equatable {
    let filter: InboxFilter
    let ids: [String]
}

/// Kind, Workspace and Done as an icon menu; the category is on
/// `InboxCategoryBar`. `reordering`, where given, adds Reorder;
/// `deleteOlder` adds Delete Older Than.
struct InboxFilterMenu: View {
    @Binding var filter: InboxFilter
    let items: [InboxItem]
    var reordering: Binding<Bool>?
    var deleteOlder: Binding<InboxDeleteOlder.Pick>?

    var body: some View {
        Menu {
            Picker("Kind", selection: $filter.kind) {
                Text("Every kind").tag(ItemKind?.none)
                ForEach(ItemKind.allCases, id: \.self) { Text($0.title).tag(Optional($0)) }
            }
            Picker("Workspace", selection: $filter.workspace) {
                Text("Every Workspace").tag(String?.none)
                ForEach(workspaces, id: \.self) { Text($0).tag(Optional($0)) }
            }
            Toggle("Show Done", isOn: $filter.showDone)
            if let reordering, !filter.isActive {
                Toggle("Reorder", isOn: reordering)
            }
            if let deleteOlder {
                Divider()
                InboxDeleteOlderMenu(pick: deleteOlder, filter: filter.category)
            }
        } label: {
            Image(systemName: filter.menuIsOn
                ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                .font(.system(size: 20))
                .foregroundStyle(filter.menuIsOn ? Palette.accent : Palette.textSecondary)
                .frame(minWidth: minTouch, minHeight: minTouch)
                .contentShape(Rectangle())
                .accessibilityLabel("Filter")
        }
        .accessibilityIdentifier("inbox.filter")
    }

    private var workspaces: [String] {
        Array(Set(items.compactMap(\.workspace))).sorted()
    }
}

extension NextModel {
    /// A drag in the unfiltered list `visible`; the server keeps the order.
    func move(in visible: [InboxItem], from source: IndexSet, to destination: Int) {
        guard let from = source.first, visible.indices.contains(from) else { return }
        let id = visible[from].id
        // `destination` counts the moved row still in place.
        let index = destination > from ? destination - 1 : destination
        Task { await inbox(.inboxMove(item: id, index: index)) }
    }
}

/// `⌥↑` / `⌥↓` move the selected item one place.
struct ReorderKeys: View {
    @Environment(NextModel.self) private var model
    let selected: String?

    var body: some View {
        Group {
            Button("") { step(-1) }.keyboardShortcut(.upArrow, modifiers: .option)
            Button("") { step(1) }.keyboardShortcut(.downArrow, modifiers: .option)
        }
        .opacity(0)
        .accessibilityHidden(true)
    }

    private func step(_ by: Int) {
        guard let id = selected, let at = model.inbox.items.firstIndex(where: { $0.id == id }) else { return }
        let to = at + by
        guard to >= 0, to < model.inbox.items.count else { return }
        Task { await model.inbox(.inboxMove(item: id, index: to)) }
    }
}
