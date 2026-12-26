import MuxaV2
import SwiftUI

/// The sidebar's Workspaces: each one folds, lists its repos on their branch
/// with the agent of the repo's checkout (open or start), the Tasks in each
/// repo, then the Tasks with no repo.
struct FocusWorkspaces: View {
    @Environment(NextModel.self) private var model
    @Environment(NextNavigation.self) private var nav
    let groups: [WorkspaceGroup]
    @Binding var selected: String?
    /// Folded Workspaces by name.
    @State private var folded: Set<String> = []
    /// Workspaces whose unused repos are shown.
    @State private var allRepos: Set<String> = []
    /// Repos whose checkout agent is starting, as `<ws>.<repo>`.
    @State private var starting: Set<String> = []

    var body: some View {
        HStack {
            SectionLabel(title: "Workspaces")
            Spacer()
            Button { nav.newTask = newTaskSeed } label: {
                Image(systemName: "plus").font(.system(size: 13, weight: .medium))
            }
            .buttonStyle(.plain)
            .foregroundStyle(Palette.textSecondary)
            .help("New Task (\(Shortcut.newTask.display))")
            .accessibilityLabel("New Task")
            .accessibilityIdentifier("sidebar.newtask")
        }
        .padding(.horizontal, 10)
        .padding(.top, 14)
        .padding(.bottom, 4)
        ForEach(groups) { group in
            VStack(alignment: .leading, spacing: 1) {
                header(group)
                if !folded.contains(group.id) { content(group) }
            }
            .padding(.bottom, 6)
        }
    }

    /// A new Task starts in the open Task's Workspace on its host (ADR 0109),
    /// else in the first Workspace.
    private var newTaskSeed: TaskSeed {
        let open = model.terminals.first { $0.id == selected } ?? model.pausedRecord(selected)?.terminal
        guard let open, let workspace = open.workspace else { return TaskSeed(workspace: model.workspaceList.first?.name) }
        return TaskSeed(workspace: workspace, host: model.hostRef(of: open.id))
    }

    private func header(_ g: WorkspaceGroup) -> some View {
        let open = !folded.contains(g.id)
        return Button {
            if open { folded.insert(g.id) } else { folded.remove(g.id) }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(Palette.textTertiary)
                    .rotationEffect(.degrees(open ? 0 : -90))
                Text(g.workspace.name).font(.system(size: 13, weight: .semibold)).foregroundStyle(Palette.text)
                if let host = g.host { HostGroupMark(host: host) }
                Spacer()
                Text("\(g.count)").font(.system(size: 11)).foregroundStyle(Palette.textTertiary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityValue(open ? "open" : "closed")
        .accessibilityIdentifier("workspace.\(g.id)")
    }

    /// The repos an agent works in; the others wait behind "N more repos".
    @ViewBuilder private func content(_ g: WorkspaceGroup) -> some View {
        let used = g.repos.filter(\.inUse)
        let more = g.repos.filter { !$0.inUse }
        let showMore = allRepos.contains(g.id)
        ForEach(showMore ? g.repos : used) { repo in
            repoRow(repo, in: g)
            tasks(repo.tasks, style: .task)
        }
        if !more.isEmpty {
            Button {
                if showMore { allRepos.remove(g.id) } else { allRepos.insert(g.id) }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: showMore ? "chevron.up" : "chevron.down").font(.system(size: 9, weight: .semibold))
                    Text(showMore ? "Fewer repos" : "\(more.count) more \(more.count == 1 ? "repo" : "repos")")
                }
                .font(.system(size: 12))
                .foregroundStyle(Palette.textTertiary)
                .padding(.leading, 26)
                .padding(.vertical, 3)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("repos.more.\(g.id)")
        }
        if !g.loose.isEmpty {
            HStack(spacing: 8) {
                Image(systemName: "folder").font(.system(size: 11))
                Text("No repo · reads all repos").font(.system(size: 12))
            }
            .foregroundStyle(Palette.textTertiary)
            .padding(.leading, 26)
            .padding(.vertical, 3)
            tasks(g.loose, style: .loose)
        }
    }

    private func repoRow(_ repo: WorkspaceGroup.Repo, in g: WorkspaceGroup) -> some View {
        let ws = g.workspace
        let key = "\(g.id).\(repo.name)"
        return HStack(spacing: 8) {
            Image(systemName: "arrow.triangle.branch")
                .font(.system(size: 11))
                .foregroundStyle(Palette.textTertiary)
            Text(repo.name)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Palette.textMid)
                .lineLimit(1)
                .truncationMode(.tail)
            if let branch = repo.branch {
                Text(branch)
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(Palette.textSecondary)
                    .lineLimit(1)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(Palette.pill, in: RoundedRectangle(cornerRadius: 4))
            }
            Spacer(minLength: 4)
            if let agent = repo.checkout {
                OpenPill { nav.open(agent) }.accessibilityIdentifier("repo.open.\(key)")
            } else {
                StartButton(busy: starting.contains(key)) { start(repo.name, in: ws, on: g.host, key: key) }
                    .disabled(model.isStaleHost(g.host))
                    .accessibilityIdentifier("repo.start.\(key)")
            }
        }
        .padding(.leading, 26)
        .padding(.trailing, 6)
        .padding(.vertical, 3)
        .selectableRow(repo.checkout.map { $0.id == selected } ?? false)
        .accessibilityElement(children: .contain)
        .accessibilityLabel([repo.name, repo.branch].compactMap { $0 }.joined(separator: " "))
        .accessibilityIdentifier("repo.\(key)")
    }

    /// The Tasks of a Thread with several stay together under its title (ADR 0123).
    private func tasks(_ list: [MuxaV2.Terminal], style: FocusTaskRow.Style) -> some View {
        ForEach(model.threadRows(list)) { rows in
            if let thread = rows.thread {
                ThreadHeader(thread: thread, size: 12).padding(.leading, 46).padding(.trailing, 10).padding(.vertical, 3)
            }
            ForEach(rows.tasks) { task($0, style: style, indent: rows.thread == nil ? 36 : 48) }
        }
    }

    private func task(_ t: MuxaV2.Terminal, style: FocusTaskRow.Style, indent: CGFloat) -> some View {
        FocusTaskRow(terminal: t, style: style, loop: model.loops[t.id], indent: indent, selected: t.id == selected) {
            selected = t.id
        }
    }

    private func start(_ repo: String, in ws: Workspace, on host: HostRef?, key: String) {
        starting.insert(key)
        Task {
            let agent = await model.startCheckout(workspace: ws, repo: repo, on: host)
            starting.remove(key)
            if let agent { nav.open(agent) }
        }
    }
}

/// The green "open" pill of a repo whose checkout agent runs.
private struct OpenPill: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Circle().fill(TaskState.working.color).frame(width: 6, height: 6)
                Text("open")
            }
            .font(.system(size: 11))
            .foregroundStyle(Palette.okText)
            .padding(.horizontal, 7)
            .frame(height: 22)
            .background(Palette.okBack, in: RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Open the checkout's agent")
    }
}

/// The outlined "▶ start" button of a repo with no checkout agent.
private struct StartButton: View {
    let busy: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: "play.fill").font(.system(size: 8))
                Text("start")
            }
            .font(.system(size: 11))
            .foregroundStyle(Palette.textSecondary)
            .padding(.horizontal, 7)
            .frame(height: 22)
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Palette.borderStrong))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(busy)
        .accessibilityLabel("Start an agent in the checkout")
    }
}
