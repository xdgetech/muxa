import MuxaV2
import SwiftUI

extension NextModel {
    /// Tasks by Workspace, in name order; Tasks without one last. Inside a
    /// Workspace, the newest state change first (ADR 0106). A Bot's talks are
    /// on its page instead (ADR 0086).
    func tasksByWorkspace(_ tasks: [Terminal]) -> [(name: String, tasks: [Terminal])] {
        let groups = Dictionary(grouping: TaskOrder.newestFirst(tasks)) { $0.workspace ?? "" }
        return groups.keys.sorted { a, b in a.isEmpty ? false : b.isEmpty ? true : a < b }
            .map { (name: $0.isEmpty ? "Other Tasks" : $0, tasks: groups[$0] ?? []) }
    }

    /// Tasks by what their agents report, in the mocks' order; paused last.
    /// The order inside each state is kept.
    func tasksByState(_ tasks: [Terminal]) -> [(state: TaskState, tasks: [Terminal])] {
        TaskState.allCases.compactMap { state in
            let list = tasks.filter { taskState($0) == state }
            return list.isEmpty ? nil : (state: state, tasks: list)
        }
    }
}

/// The phone's Workspaces tab (PhoneSpaces mock): the Tasks by Workspace,
/// each with its state, and New Task.
struct PhoneTasks: View {
    @Environment(NextModel.self) private var model
    @Environment(NextNavigation.self) private var nav

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                    ScreenTitle(title: "Workspaces") {
                        NewTaskButton(id: "home.newtask")
                            .labelStyle(.iconOnly)
                            .buttonStyle(RaisedIconStyle(round: true))
                    }
                    .padding(.horizontal, 6)
                    .padding(.bottom, 4)
                    let order = model.focusOrder
                    if !order.needsYou.isEmpty {
                        TaskCard(name: TaskState.needsYou.title, tasks: order.needsYou)
                    }
                    if !order.recent.isEmpty {
                        // Its rows are in their Workspace too, so they get their own identifiers.
                        TaskCard(name: "Recent", tasks: order.recent, idPrefix: "recent")
                    }
                    // A Recent Task stays in its Workspace too, so each card shows all its work.
                    ForEach(model.tasksByWorkspace(order.recent + order.rest), id: \.name) { group in
                        WorkspaceCard(name: group.name, tasks: group.tasks, workspace: group.tasks.first?.workspace)
                    }
                    if !model.focusOthers.isEmpty {
                        OtherTerminalsCard(terminals: model.focusOthers)
                    }
                    if model.focusTasks.isEmpty {
                        Text("No Tasks run. Start one with New Task.")
                            .foregroundStyle(Palette.textSecondary)
                            .padding(.top, 20)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.top, 8)
                .padding(.bottom, 16)
            }
            .background(Palette.ground)
            .toolbar(.hidden, for: .navigationBar)
        }
        .tint(Palette.accent)
    }
}

/// One Workspace's Tasks in a card, as the PhoneSpaces mock.
private struct WorkspaceCard: View {
    @Environment(NextNavigation.self) private var nav
    let name: String
    let tasks: [Terminal]
    let workspace: String?

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(name).font(.system(size: 16, weight: .semibold)).foregroundStyle(Palette.text)
                Spacer()
                Text("\(tasks.count) Task\(tasks.count == 1 ? "" : "s")")
                    .font(.system(size: 12))
                    .foregroundStyle(Palette.textTertiary)
            }
            .padding(.horizontal, 14)
            .padding(.top, 12)
            .padding(.bottom, 8)
            ForEach(tasks) { t in
                Divider().overlay(Palette.divider)
                TaskRow(terminal: t) { nav.open(t) }
            }
            Divider().overlay(Palette.divider)
            Button { nav.newTask = TaskSeed(workspace: workspace) } label: {
                Label("New Task", systemImage: "plus")
                    .font(.system(size: 14))
                    .frame(maxWidth: .infinity, minHeight: minTouch, alignment: .leading)
                    .padding(.horizontal, 14)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(Palette.accent)
        }
        .card(border: true)
    }
}

/// Needs you or Recent (ADR 0106): each row names its Workspace.
private struct TaskCard: View {
    @Environment(NextNavigation.self) private var nav
    let name: String
    let tasks: [Terminal]
    var idPrefix = "terminal"

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(name).font(.system(size: 16, weight: .semibold)).foregroundStyle(Palette.text)
                Spacer()
            }
            .padding(.horizontal, 14)
            .padding(.top, 12)
            .padding(.bottom, 8)
            ForEach(tasks) { t in
                Divider().overlay(Palette.divider)
                TaskRow(terminal: t, showsWorkspace: true, idPrefix: idPrefix) { nav.open(t) }
            }
        }
        .card(border: true)
    }
}

/// Live terminals that are not Tasks, in one card that starts closed.
private struct OtherTerminalsCard: View {
    @Environment(NextNavigation.self) private var nav
    let terminals: [Terminal]
    @State private var open = false

    var body: some View {
        VStack(spacing: 0) {
            Button { open.toggle() } label: {
                HStack {
                    Text(OtherTerminals.title).font(.system(size: 16, weight: .semibold)).foregroundStyle(Palette.text)
                    Spacer()
                    Text(OtherTerminals.count(terminals.count))
                        .font(.system(size: 12))
                        .foregroundStyle(Palette.textTertiary)
                    Image(systemName: open ? "chevron.up" : "chevron.down")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(Palette.textTertiary)
                }
                .padding(.horizontal, 14)
                .frame(minHeight: minTouch)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .otherTerminalsToggle(open: open)
            if open {
                ForEach(terminals) { t in
                    Divider().overlay(Palette.divider)
                    TaskRow(terminal: t) { nav.open(t) }
                }
            }
        }
        .card(border: true)
    }
}

/// A Task in a Workspace's card: its state dot, title, place and state. A
/// paused Task's row is dimmed; a Task's row has Pause or Resume in its menu.
private struct TaskRow: View {
    @Environment(NextModel.self) private var model
    let terminal: Terminal
    /// Outside a Workspace card the row says the Workspace too.
    var showsWorkspace = false
    var idPrefix = "terminal"
    var open: () -> Void

    var body: some View {
        let state = model.taskState(terminal)
        Button(action: open) {
            HStack(spacing: 10) {
                StateDot(color: state.color)
                VStack(alignment: .leading, spacing: 1) {
                    Text(terminal.title).foregroundStyle(Palette.text).lineLimit(1)
                    if let place = showsWorkspace ? terminal.pathText : terminal.placeText {
                        Text(place).font(.system(size: 12)).foregroundStyle(Palette.textTertiary)
                    }
                }
                .padding(.vertical, 6)
                Spacer()
                if terminal.status != nil || state == .paused {
                    Text(state.title.lowercased()).font(.system(size: 12.5)).foregroundStyle(state.color)
                }
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(Palette.textTertiary)
            }
            .padding(.horizontal, 14)
            .frame(minHeight: minTouch)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(state == .paused ? 0.6 : 1)
        .accessibilityElement(children: .combine)
        .accessibilityValue(state == .paused ? "paused" : "")
        .accessibilityIdentifier("\(idPrefix).\(terminal.id)")
        .pauseMenu(terminal)
    }
}
