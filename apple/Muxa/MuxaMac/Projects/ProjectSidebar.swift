import MuxaV2
import SwiftUI

/// The left column of Projects (ADR 0128): a tree of every Workspace's Projects
/// with their open Threads, what is in no Thread, and the message whose place
/// the host finds. It looks and folds as Focus's sidebar does.
struct ProjectSidebar: View {
    @Environment(NextModel.self) private var model
    @Environment(NextNavigation.self) private var nav
    @State private var folds = ProjectFolds()
    @FocusState private var focused: Bool

    var body: some View {
        let tree = ProjectTree(groups: model.projectGroups, folds: folds)
        let picked = picked(in: tree)
        // Read before the message field takes the request.
        let writing = nav.wantsWriting
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 2) {
                        heading
                        ForEach(tree.groups) { group($0, in: tree, picked: picked) }
                        others
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 10)
                }
                .focusable()
                .focusEffectDisabled()
                .focused($focused)
                .onMoveCommand { direction in
                    if let step = tree.step(direction, from: picked) { take(step) }
                }
                .accessibilityIdentifier("work.list")
                .onAppear { if !writing { focused = true } }
                .onChange(of: picked, initial: true) { _, row in
                    if let row { proxy.scrollTo(row) }
                }
            }
            WorkMessages()
        }
        // Wider than Focus's: the message field needs the room.
        .column(width: 340)
        .task { await model.refreshWorkspaces() }
    }

    @ViewBuilder private var heading: some View {
        HStack {
            SectionLabel(title: "Projects")
            Spacer()
            if !model.workPlaces.isEmpty {
                NewProjectButton()
                    .labelStyle(.iconOnly)
                    .menuIndicator(.hidden)
                    .buttonStyle(.plain)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Palette.textSecondary)
                    .help("New Project")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        if model.workPlaces.isEmpty {
            Text("This host has no Workspace yet. Add one in Settings.")
                .font(.system(size: 13))
                .foregroundStyle(Palette.textSecondary)
                .padding(.horizontal, 10)
        }
    }

    private func group(_ g: ProjectGroup, in tree: ProjectTree, picked: ProjectTree.Row?) -> some View {
        let open = tree.isOpen(g)
        let row = ProjectTree.Row.project(g.place)
        return VStack(alignment: .leading, spacing: 1) {
            ProjectTreeRow(group: g, open: open, selected: picked == row) {
                take(.setOpen(g.place, !open))
            } pick: {
                take(.pick(row))
            }
            .id(row)
            if open {
                ForEach(g.threads) { t in
                    let row = ProjectTree.Row.thread(t.id, in: g.place)
                    ThreadTreeRow(thread: t, selected: picked == row) { take(.pick(row)) }.id(row)
                }
            }
        }
        .padding(.bottom, open ? 6 : 0)
    }

    /// Tasks of an older host, then the other terminals.
    @ViewBuilder private var others: some View {
        let tasks = model.tasksOutsideWork
        if !tasks.isEmpty {
            SectionLabel(title: "Other Tasks", count: tasks.count).sidebarHeading()
            ForEach(tasks) { t in
                FocusTaskRow(terminal: t, style: .recent, loop: model.loops[t.id], selected: false) { nav.open(t) }
            }
        }
        OtherTerminalsSection(selected: nil) { nav.open($0) }
    }

    private func picked(in tree: ProjectTree) -> ProjectTree.Row? {
        guard let thread = nav.workThread else { return tree.row(thread: nil, in: nav.workProject) }
        let place = tree.groups.first { g in g.threads.contains { $0.id == thread } }?.place
            ?? nav.workProject
            ?? tree.groups.first { g in model.doneThreads(in: g.place).contains { $0.id == thread } }?.place
        return tree.row(thread: thread, in: place)
    }

    private func take(_ step: ProjectTree.Step) {
        focused = true
        switch step {
        case .pick(.project(let place)): nav.openProject(place)
        case .pick(.thread(let id, _)): nav.openThread(id)
        case .setOpen(let place, let open): folds.set(place, open: open)
        }
    }
}

/// A Project: the mark opens and closes it, its name picks it. It says where a
/// message to the Bot from it stands. Closed, it also stands for its Threads:
/// their messages, and how many wait for the user.
private struct ProjectTreeRow: View {
    @Environment(NextModel.self) private var model
    let group: ProjectGroup
    let open: Bool
    let selected: Bool
    let toggle: () -> Void
    let pick: () -> Void

    var body: some View {
        let title = model.title(group.place)
        HStack(spacing: 0) {
            if group.threads.isEmpty {
                Color.clear.frame(width: Self.markWidth, height: 1)
            } else {
                Button(action: toggle) {
                    FoldMark(open: open)
                        .frame(width: Self.markWidth)
                        .frame(maxHeight: .infinity)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(open ? "Close" : "Open") \(title)")
                .accessibilityValue(open ? "open" : "closed")
                .accessibilityIdentifier("work.fold.\(group.place.tag)")
            }
            Button(action: pick) {
                HStack(spacing: 6) {
                    Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(Palette.text)
                    if let workspace = model.workspaceLabel(group.place) {
                        Text(workspace).font(.system(size: 11)).foregroundStyle(Palette.textTertiary)
                    }
                    Spacer(minLength: 0)
                    HStack(spacing: 8) {
                        if let talk { BotTalkMark(state: talk) }
                        count
                    }
                    .font(.system(size: 11))
                    .fixedSize()
                }
                .lineLimit(1)
                .padding(.trailing, 10)
                .padding(.vertical, 5)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(title)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
            .accessibilityIdentifier("work.project.\(group.place.tag)")
        }
        .fixedSize(horizontal: false, vertical: true)
        .selectableRow(selected)
        .opacity(model.isStaleHost(group.place.at.host) ? 0.55 : 1)
    }

    private var talk: BotTalk.State? {
        let own = model.talk(at: group.place)
        return open ? own : ([own] + group.threads.map(model.talk(about:))).compactMap { $0 }.mostUrgent
    }

    @ViewBuilder private var count: some View {
        let waiting = group.threads.filter { model.workState($0) == .needsYou }.count
        if !open, waiting > 0 {
            HStack(spacing: 5) {
                StateDot(color: TaskState.needsYou.color, size: 7)
                Text(waiting == 1 ? "1 needs you" : "\(waiting) need you").foregroundStyle(TaskState.needsYou.color)
            }
        } else if !group.threads.isEmpty {
            Text("\(group.threads.count)").foregroundStyle(Palette.textTertiary)
                .accessibilityLabel("\(group.threads.count) open")
        }
    }

    private static let markWidth: CGFloat = 26
}

/// An open Thread under its Project. One that waits for the user is on the
/// amber ground, as in Focus, with the reason under its title.
private struct ThreadTreeRow: View {
    @Environment(NextModel.self) private var model
    let thread: WorkThread
    let selected: Bool
    let pick: () -> Void

    var body: some View {
        let state = model.workState(thread)
        let waits = state == .needsYou
        Button(action: pick) {
            HStack(spacing: 8) {
                StateDot(color: state.color, size: 8)
                VStack(alignment: .leading, spacing: 1) {
                    Text(thread.title)
                    if waits { ThreadWaitLine(thread: thread).font(.system(size: 11)) }
                }
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                if let talk = model.talk(about: thread) {
                    BotTalkMark(state: talk).font(.system(size: 11))
                } else if !waits {
                    Text(state.title.lowercased()).font(.system(size: 11)).foregroundStyle(state.color)
                }
            }
            .font(.system(size: 13))
            .foregroundStyle(selected || waits ? Palette.text : Palette.textMid)
            .padding(.leading, 26)
            .padding(.trailing, 10)
            .padding(.vertical, 5)
            .background(waits && !selected ? Palette.bannerBack : .clear, in: RoundedRectangle(cornerRadius: 7))
            .selectableRow(selected)
            .opacity(state == .paused ? 0.6 : 1)
            .staleDimmed(thread.id)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(thread.title)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityIdentifier("work.thread.\(thread.id)")
    }
}
