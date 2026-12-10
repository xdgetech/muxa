import MuxaV2
import SwiftUI

/// The Mac's Home (ADR 0066, ADR 0070) as the desktop mock: the header, the
/// Inbox in the user's order beside the picked item, and the keys at the foot.
/// Bots and their Routines have their own page.
struct HomeView: View {
    @Environment(NextModel.self) private var model
    @Environment(NextNavigation.self) private var nav
    var openTerminal: (Terminal) -> Void = { _ in }
    var showFocus: () -> Void = {}

    @State private var selected: String?
    @State private var filter = InboxFilter()

    var body: some View {
        VStack(spacing: 0) {
            HomeHeader(openTerminal: openTerminal, showFocus: showFocus)
            HStack(spacing: 0) {
                HomeInboxColumn(selected: $selected, filter: $filter, open: openTask)
                    .column(width: 540, background: Palette.ground)
                detail
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Palette.pane)
            }
            LinkBanner()
            KeyLegend(items: [
                ("↑ ↓", "select"),
                (Shortcut.move.display, "move"),
                ("⏎", "open in Focus"),
                (Shortcut.open.display, "main action"),
                (Shortcut.later.display, "later"),
                (Shortcut.done.display, "done"),
                (Shortcut.capture.display, "capture"),
            ]) {
                if model.isConnected { HostSummary(look: .strip) }
            }
        }
        .background(Palette.ground)
        .onAppear {
            if let id = nav.showItem {
                // A Bot's page asked for this item; Done items show with the Done filter,
                // and a filter that would hide it is cleared.
                let done = model.inbox.done.contains(where: { $0.id == id })
                let item = (model.inbox.items + model.inbox.done).first { $0.id == id }
                if let item, filter.apply([item]).isEmpty { filter = InboxFilter(showDone: filter.showDone) }
                if done { filter.showDone = true }
                selected = id
                nav.showItem = nil
            }
            keepSelection(was: [])
        }
        .onChange(of: InboxListState(filter: filter, ids: visible.map(\.id))) { old, new in
            if old.filter != new.filter {
                selected = filter.selection(keeping: selected, in: model.inbox)
            } else {
                keepSelection(was: old.ids)
            }
        }
    }

    private var visible: [InboxItem] { filter.apply(model.inbox.items) }

    @ViewBuilder
    private var detail: some View {
        if let id = selected, let item = (model.inbox.items + model.inbox.done).first(where: { $0.id == id }) {
            let position = model.inbox.items.firstIndex(where: { $0.id == id }).map { $0 + 1 }
            HomeDetailPane(item: item, position: position) {
                // The list may have dropped the item already; keepSelection then picked the one below.
                if visible.contains(where: { $0.id == id }) { selected = filter.next(after: id, in: visible) }
            }
                .id(item.id)
        } else {
            ContentUnavailableView(
                model.inbox.items.isEmpty ? "Inbox zero"
                    : visible.isEmpty ? filter.emptyText(inboxEmpty: false) : "Select an item",
                systemImage: "tray")
        }
    }

    /// The mock always shows an item. When the picked one leaves the list
    /// (Done, Later), the item that took its place, the one below, is picked;
    /// the last one when it was at the end.
    private func keepSelection(was old: [String]) {
        let shown = visible + (filter.showDone ? filter.apply(model.inbox.done) : [])
        if let selected, shown.contains(where: { $0.id == selected }) { return }
        guard !visible.isEmpty else { return selected = nil }
        let at = selected.flatMap { old.firstIndex(of: $0) } ?? 0
        selected = visible[min(at, visible.count - 1)].id
    }

    /// `⏎` on a row: the item's Task in Focus, while its agent runs.
    private func openTask(_ item: InboxItem) {
        guard let id = item.terminal, let t = model.terminals.first(where: { $0.id == id && $0.live }) else { return }
        openTerminal(t)
    }
}
