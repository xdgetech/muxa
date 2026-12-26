import MuxaV2
import SwiftUI

/// The tablet's sidebar: a title and the message button (New Bot on Bots), the
/// Inbox | Work | Bots segments, the list, and the host and Settings at the foot.
struct TabletSidebar: View {
    @Environment(NextModel.self) private var model
    @Environment(NextNavigation.self) private var nav
    let mode: Binding<NextNavigation.Tab>
    @Binding var selectedItem: String?
    @Binding var selectedBot: BotsDestination?
    @Binding var botPath: [BotsDestination]
    @Binding var selectedSetting: SettingsPlace?
    @Binding var filter: InboxFilter
    @State private var reordering = false
    @State private var deleteOlder = InboxDeleteOlder.Pick()
    @State private var addingBot = false

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 14) {
                HStack(spacing: 10) {
                    Text(title).font(.system(size: 22, weight: .bold)).foregroundStyle(Palette.text)
                    Spacer()
                    if mode.wrappedValue == .inbox {
                        InboxFilterMenu(filter: $filter, items: model.inbox.items, reordering: $reordering,
                                        deleteOlder: $deleteOlder)
                    }
                    if mode.wrappedValue == .bots {
                        Button("New Bot", systemImage: "plus") { addingBot = true }
                            .labelStyle(.iconOnly)
                            .buttonStyle(RaisedIconStyle())
                            .disabled(!model.canAddBot)
                            .accessibilityIdentifier("bots.new")
                    } else {
                        WorkspaceBotButton()
                            .labelStyle(.iconOnly)
                            .buttonStyle(RaisedIconStyle())
                    }
                }
                SegmentBar(segments: segments, selection: mode, ground: Palette.ground)
            }
            .padding(.horizontal, 16)
            .padding(.top, 20)
            .padding(.bottom, 12)
            switch mode.wrappedValue {
            case .tasks: WorkList(picked: nav.focus ? nil : nav.workThread) { id in
                nav.focus = false
                nav.workThread = id
            }
            case .bots: bots
            case .hosts: settings
            default: inbox
            }
            footer
        }
        .background(Palette.surface)
        .sheet(isPresented: $addingBot) { NewBotForm() }
        .inboxDeleteOlder($deleteOlder, filter: filter.category)
    }

    private var title: String {
        switch mode.wrappedValue {
        case .tasks: "Work"
        case .bots: "Bots"
        case .hosts: "Settings"
        default: filter.title
        }
    }

    private var segments: [Segment<NextNavigation.Tab>] {
        let count = model.inbox.items.count
        return [
            Segment(value: .inbox, title: count > 0 ? "Inbox \(count)" : "Inbox", id: "mode.home"),
            Segment(value: .tasks, title: "Work", id: "mode.work"),
            Segment(value: .bots, title: "Bots", id: "home.bots"),
        ]
    }

    // MARK: Inbox

    private var inbox: some View {
        let visible = filter.apply(model.inbox.items)
        return List {
            Group {
                NeedsYouBanner(open: nav.open) { nav.tab = .tasks }
                CaptureField()
                InboxCategoryBar(filter: $filter, inbox: model.inbox)
                InboxFilterStrip(filter: $filter, total: model.inbox.items.count, shown: visible.count)
            }
            .cardRow(vertical: 4)
            if model.getStarted { GetStartedCard().cardRow() }
            ForEach(visible) { item in
                Button { show(item) } label: {
                    ItemCard(item: item, picked: item.id == selectedItem)
                }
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
                        Button { show(item) } label: {
                            ItemCard(item: item, picked: item.id == selectedItem)
                        }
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
        .background { ReorderKeys(selected: selectedItem) }
    }

    /// The picked item shows in place of an open Task.
    private func show(_ item: InboxItem) {
        nav.focus = false
        selectedItem = item.id
    }

    // MARK: Bots

    private var bots: some View {
        BotsList(picked: selectedBot, showsChevrons: false) { dest in
            selectedBot = dest
            botPath = []
        }
    }

    // MARK: Settings

    private var settings: some View {
        SettingsIndex(picked: selectedSetting) { selectedSetting = $0 }
    }

    private var footer: some View {
        VStack(spacing: 0) {
            if model.isConnected {
                HostSummary(look: .card).padding(.horizontal, 12).padding(.top, 8)
            }
            HStack {
                HostMenu()
                Spacer()
                Button("Settings", systemImage: "gearshape") { mode.wrappedValue = .hosts }
                    .labelStyle(.iconOnly)
                    .buttonStyle(BareIconStyle(color: mode.wrappedValue == .hosts ? Palette.text : Palette.textTertiary))
                    .accessibilityIdentifier("home.settings")
            }
            .padding(.horizontal, 16)
        }
        .overlay(alignment: .top) { Rectangle().fill(Palette.border).frame(height: 1) }
        .overlay(alignment: .bottom) { LinkBanner() }
    }
}
