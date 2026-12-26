import MuxaV2
import SwiftUI

/// The phone's Inbox (PhoneInbox mock): the title and the host, who needs you,
/// Capture, and the items as cards. Swipe for Done and Later; tap for the item.
struct PhoneInbox: View {
    @Environment(NextModel.self) private var model
    @Environment(NextNavigation.self) private var nav
    @State private var filter = InboxFilter()
    @State private var reordering = false
    @State private var deleteOlder = InboxDeleteOlder.Pick()

    var body: some View {
        NavigationStack(path: Bindable(nav).inboxPath) {
            VStack(spacing: 0) {
                header
                list
            }
            .background(Palette.ground)
            .navigationTitle("Inbox")
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: String.self) { id in detail(id) }
            .safeAreaInset(edge: .bottom) { LinkBanner() }
        }
        .tint(Palette.accent)
        .inboxDeleteOlder($deleteOlder, filter: filter.category)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            ScreenTitle(title: filter.title) {
                HostMenu()
                WorkspaceBotButton().labelStyle(.iconOnly).buttonStyle(RaisedIconStyle())
                InboxFilterMenu(filter: $filter, items: model.inbox.items, reordering: $reordering,
                                deleteOlder: $deleteOlder)
            }
            if model.isConnected { HostSummary(look: .chip) }
            NeedsYouBanner(open: nav.open) { nav.tab = .tasks }
            CaptureField()
            InboxCategoryBar(filter: $filter, inbox: model.inbox)
            InboxFilterStrip(filter: $filter, total: model.inbox.items.count, shown: visible.count)
        }
        .padding(.horizontal, 18)
        .padding(.top, 8)
        .padding(.bottom, 10)
    }

    private var visible: [InboxItem] { filter.apply(model.inbox.items) }

    private var list: some View {
        List {
            if model.getStarted { GetStartedCard().cardRow() }
            ForEach(visible) { item in
                Button { nav.inboxPath.append(item.id) } label: { ItemCard(item: item) }
                    .buttonStyle(.plain)
                    .cardRow()
                    .swipeActions(edge: .trailing) { ItemSwipeActions(item: item) }
            }
            .onMove(perform: filter.isActive ? nil : { model.move(in: visible, from: $0, to: $1) })
            if visible.isEmpty, !model.getStarted {
                Text(filter.emptyText(inboxEmpty: model.inbox.items.isEmpty))
                    .foregroundStyle(Palette.textSecondary)
                    .cardRow(vertical: 12, horizontal: 18)
            }
            let done = filter.apply(model.inbox.done)
            if filter.showDone, !done.isEmpty {
                Section {
                    ForEach(done) { item in
                        Button { nav.inboxPath.append(item.id) } label: { ItemCard(item: item) }
                            .buttonStyle(.plain)
                            .cardRow()
                    }
                } header: {
                    GroupHeader(title: "Done", color: TaskState.done.color)
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .environment(\.editMode, .constant(reordering && !filter.isActive ? .active : .inactive))
        .accessibilityIdentifier("inbox.list")
    }

    @ViewBuilder
    private func detail(_ id: String) -> some View {
        if let item = (model.inbox.items + model.inbox.done).first(where: { $0.id == id }) {
            let position = model.inbox.items.firstIndex(where: { $0.id == id }).map { $0 + 1 }
            InboxItemPane(item: item, position: position) { nav.inboxPath.removeAll() }
        } else {
            ContentUnavailableView("Not in the Inbox", systemImage: "tray")
        }
    }
}
