import MuxaV2
import SwiftUI

/// Focus's left column: who needs the user, the Workspaces with their repos
/// and Tasks, the folded other terminals, and the Routines' health at the
/// foot. Plain views on the surface tone, not a sidebar List (a material).
struct FocusSidebar: View {
    @Environment(NextModel.self) private var model
    @Binding var selected: String?
    /// The other terminals start closed: Tasks are what Focus is for.
    @State private var showOthers = false

    var body: some View {
        let grouped = model.sidebarTree
        let recent = model.focusOrder.recent
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    if !model.focusNeedsYou.isEmpty { needsYou }
                    if !recent.isEmpty { self.recent(recent) }
                    FocusWorkspaces(groups: grouped.groups, selected: $selected)
                    if !grouped.unplaced.isEmpty {
                        header { SectionLabel(title: "Tasks") }
                        ForEach(grouped.unplaced) { row($0, style: .task) }
                    }
                    if !model.focusOthers.isEmpty { others }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 10)
            }
            RoutinesFooter()
            if model.isConnected { HostSummary(look: .sidebarFoot).padding(.bottom, 4) }
        }
        .frame(width: 280)
        .frame(maxHeight: .infinity)
        .background(Palette.surface)
        .task { await model.refreshWorkspaces() }
        .overlay(alignment: .trailing) { Rectangle().fill(Palette.border).frame(width: 1) }
    }

    @ViewBuilder private var needsYou: some View {
        HStack {
            SectionLabel(title: "Needs you · \(model.focusNeedsYou.count)", color: TaskState.needsYou.color)
            Spacer()
            KeyHint("\(Shortcut.nextNeedsYou.display) next")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        ForEach(model.focusNeedsYou) { row($0, style: .needsYou) }
    }

    /// The Tasks the user opened lately (ADR 0106). They stay in their repo
    /// too, so the tree still shows all the work of each place.
    @ViewBuilder private func recent(_ list: [MuxaV2.Terminal]) -> some View {
        header { SectionLabel(title: "Recent") }
        ForEach(list) { row($0, style: .recent) }
    }

    @ViewBuilder private var others: some View {
        header {
            Button { showOthers.toggle() } label: {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .bold))
                        .rotationEffect(.degrees(showOthers ? 90 : 0))
                    SectionLabel(title: OtherTerminals.title)
                    Spacer()
                    Text(OtherTerminals.count(model.focusOthers.count))
                        .font(.system(size: 11))
                }
                .foregroundStyle(Palette.textTertiary)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .otherTerminalsToggle(open: showOthers)
        }
        if showOthers {
            ForEach(model.focusOthers) { row($0, style: .other) }
        }
    }

    private func header<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        content()
            .padding(.horizontal, 10)
            .padding(.top, 14)
            .padding(.bottom, 4)
    }

    private func row(_ t: MuxaV2.Terminal, style: FocusTaskRow.Style) -> some View {
        FocusTaskRow(terminal: t, style: style, loop: model.loops[t.id], selected: t.id == selected) {
            selected = t.id
        }
    }
}

extension NextModel {
    /// The Workspace tree, the newest state change first in each repo
    /// (ADR 0106). Needs-you Tasks are listed once, on top, not again in their
    /// Workspace.
    /// Each host's Workspaces are their own groups (ADR 0109).
    var sidebarTree: (groups: [WorkspaceGroup], unplaced: [MuxaV2.Terminal]) {
        let tasks = TaskOrder.newestFirst(focusTasks)
        let hidden = Set(focusNeedsYou.map(\.id))
        var groups: [WorkspaceGroup] = []
        var unplaced: [MuxaV2.Terminal] = []
        for c in shown {
            let own = tasks.filter { hostRef(of: $0.id) == c.key }
            let tree = WorkspaceGroup.make(c.workspaceList, tasks: own, hidden: hidden, host: c.key) { self.qualify($0, c.key) }
            groups += tree.groups
            unplaced += tree.unplaced
        }
        return (groups.sorted { ($0.workspace.name, shownRank($0.host)) < ($1.workspace.name, shownRank($1.host)) }, unplaced)
    }

    /// The sidebar's Tasks top to bottom, each once: Next and Previous Task walk it.
    var sidebarOrder: [MuxaV2.Terminal] {
        let tree = sidebarTree
        let inTree = tree.groups.flatMap { g in g.repos.flatMap(\.tasks) + g.loose } + tree.unplaced
        let all = focusNeedsYou + focusOrder.recent + inTree
        var seen = Set<String>()
        return all.filter { seen.insert($0.id).inserted }
    }
}

/// "Bots · N running · N failed": opens Bots, where the Routines are (ADR 0086).
private struct RoutinesFooter: View {
    @Environment(NextModel.self) private var model
    @Environment(NextNavigation.self) private var nav

    var body: some View {
        let routines = model.hostRoutines.map(\.routine)
        let running = routines.filter { $0.health == .running }.count
        let failed = routines.filter { $0.health == .failed }.count
        Button {
            nav.focus = false
            nav.tab = .bots
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "sparkles").font(.system(size: 13, weight: .medium))
                Text("Bots")
                Spacer()
                Text("\(running) running · \(failed) failed").font(.system(size: 11))
            }
            .foregroundStyle(Palette.textSecondary)
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .overlay(alignment: .top) { Rectangle().fill(Palette.border).frame(height: 1).padding(.horizontal, 8) }
        .help("Bots (\(Shortcut.bots.display))")
        .accessibilityIdentifier("focus.bots")
    }
}
