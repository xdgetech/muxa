import MuxaV2
import SwiftUI

/// Work (ADR 0127): one Workspace at a time, a message to its Bot, then its
/// Threads by Project. Each platform shows the picked Thread its own way.
struct WorkList: View {
    @Environment(NextModel.self) private var model
    @Environment(NextNavigation.self) private var nav
    /// The Thread beside the list; nil on a phone.
    var picked: String?
    let open: (String) -> Void
    @State private var showDone = false
    @AppStorage("workspacebot.last") private var last = ""

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if let place {
                    if model.workPlaces.count > 1 { picker(place) }
                    BotMessageField(place: place).id(place)
                    threads(place)
                } else {
                    Text("This host has no Workspace yet. Add one in Settings.").foregroundStyle(Palette.textSecondary)
                    NewTaskButton(id: "home.newtask").buttonStyle(QuietButtonStyle())
                }
                WorkOthers()
            }
            .padding(.horizontal, 12)
            .padding(.top, 4)
            .padding(.bottom, 16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityIdentifier("work.list")
        .task { await model.refreshWorkspaces() }
    }

    /// The last one used, also by the Bot's sheet.
    private var place: WorkspaceBotPlace? {
        let all = model.workPlaces
        return all.first { $0.key == last } ?? all.first
    }

    private func picker(_ place: WorkspaceBotPlace) -> some View {
        Menu {
            ForEach(model.workPlaces, id: \.self) { p in
                let waiting = model.waitingCount(in: p)
                Button(model.workTitle(p) + (waiting > 0 ? " · \(waiting) need you" : "")) { last = p.key }
            }
        } label: {
            HStack(spacing: 6) {
                Text(model.workTitle(place)).font(.system(size: 16, weight: .semibold)).lineLimit(1)
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 11, weight: .semibold))
            }
            .foregroundStyle(Palette.text)
            .frame(minHeight: minTouch)
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .fixedSize()
        .accessibilityIdentifier("work.workspace")
    }

    @ViewBuilder private func threads(_ place: WorkspaceBotPlace) -> some View {
        let groups = model.workGroups(in: place)
        ForEach(groups) { g in
            VStack(spacing: 6) {
                // One group without a Project needs no title.
                if g.project != nil || groups.count > 1 {
                    GroupHeader(title: g.project ?? "No Project", count: g.threads.count)
                }
                card(g.threads)
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("work.project.\(g.project ?? "none")")
        }
        if groups.isEmpty {
            Text("No work is open in \(place.workspace). Write what you want done, and the Bot starts it.")
                .font(.system(size: 14))
                .foregroundStyle(Palette.textSecondary)
        }
        let done = model.doneThreads(in: place)
        if !done.isEmpty {
            Button(showDone ? "Hide Done" : "Show Done (\(done.count))") { showDone.toggle() }
                .buttonStyle(.plain)
                .font(.system(size: 14))
                .foregroundStyle(Palette.accent)
                .frame(minHeight: minTouch)
                .accessibilityIdentifier("work.done")
            if showDone { card(done) }
        }
    }

    private func card(_ threads: [WorkThread]) -> some View {
        VStack(spacing: 0) {
            ForEach(Array(threads.enumerated()), id: \.element.id) { i, t in
                if i > 0 { Divider().overlay(Palette.divider) }
                WorkThreadRow(thread: t, picked: t.id == picked) { open(t.id) }
            }
        }
        .card(border: true)
    }
}

extension WorkspaceBotPlace {
    /// How `workspacebot.last` names it.
    var key: String { "\(host.stable)/\(workspace)" }
}

/// A Thread: what it waits for, its title, and how far it is.
private struct WorkThreadRow: View {
    @Environment(NextModel.self) private var model
    let thread: WorkThread
    let picked: Bool
    let open: () -> Void

    var body: some View {
        let state = model.workState(thread)
        Button(action: open) {
            HStack(spacing: 10) {
                StateDot(color: state.color)
                VStack(alignment: .leading, spacing: 2) {
                    Text(thread.title).foregroundStyle(Palette.text).lineLimit(2).multilineTextAlignment(.leading)
                    if let detail {
                        Text(detail).font(.system(size: 12)).foregroundStyle(Palette.textTertiary).lineLimit(1)
                    }
                }
                .padding(.vertical, 8)
                Spacer(minLength: 6)
                Text(state.title.lowercased()).font(.system(size: 12.5)).foregroundStyle(state.color)
            }
            .padding(.horizontal, 14)
            .frame(minHeight: minTouch)
            .background(picked ? Palette.rowSelected : .clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .staleDimmed(thread.id)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("work.thread.\(thread.id)")
    }

    private var detail: String? {
        if let plan = thread.plan, plan.isOpen {
            let done = plan.steps.filter { $0.state == "accepted" }.count
            return "Plan: \(done) of \(plan.steps.count) steps done"
        }
        if thread.tasks.count > 1 { return "\(thread.tasks.count) Tasks" }
        return model.focusTasks.first { $0.id == thread.tasks.first?.terminal }?.placeText
    }
}

/// What is not in a Thread: Tasks of an older host, then the other terminals, which start closed.
private struct WorkOthers: View {
    @Environment(NextModel.self) private var model
    @Environment(NextNavigation.self) private var nav
    @State private var showTerminals = false

    var body: some View {
        let tasks = model.tasksOutsideWork
        if !tasks.isEmpty {
            VStack(spacing: 6) {
                GroupHeader(title: "Other Tasks", count: tasks.count)
                rows(tasks)
            }
        }
        let terminals = model.focusOthers
        if !terminals.isEmpty {
            VStack(spacing: 6) {
                Button { showTerminals.toggle() } label: {
                    HStack(spacing: 6) {
                        GroupHeader(title: OtherTerminals.title, count: terminals.count)
                        Image(systemName: showTerminals ? "chevron.up" : "chevron.down")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(Palette.textTertiary)
                    }
                    .frame(minHeight: minTouch)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .otherTerminalsToggle(open: showTerminals)
                if showTerminals { rows(terminals) }
            }
        }
    }

    private func rows(_ list: [Terminal]) -> some View {
        VStack(spacing: 0) {
            ForEach(Array(list.enumerated()), id: \.element.id) { i, t in
                if i > 0 { Divider().overlay(Palette.divider) }
                WorkTerminalRow(terminal: t) { nav.open(t) }
            }
        }
        .card(border: true)
    }
}

/// A terminal with its place and state; a Task's row has Pause or Resume in its menu.
private struct WorkTerminalRow: View {
    @Environment(NextModel.self) private var model
    let terminal: Terminal
    let open: () -> Void

    var body: some View {
        let state = model.taskState(terminal)
        Button(action: open) {
            HStack(spacing: 10) {
                StateDot(color: state.color)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 6) {
                        Text(terminal.title).foregroundStyle(Palette.text).lineLimit(1)
                        AgentTag(terminal: terminal)
                    }
                    Text(terminal.pathText).font(.system(size: 12)).foregroundStyle(Palette.textTertiary).lineLimit(1)
                }
                .padding(.vertical, 6)
                Spacer(minLength: 6)
                RowHostMark(id: terminal.id)
                if terminal.status != nil || state == .paused {
                    Text(state.title.lowercased()).font(.system(size: 12.5)).foregroundStyle(state.color)
                }
            }
            .padding(.horizontal, 14)
            .frame(minHeight: minTouch)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(state == .paused ? 0.6 : 1)
        .staleDimmed(terminal.id)
        .accessibilityElement(children: .combine)
        .accessibilityValue(state == .paused ? "paused" : "")
        .accessibilityIdentifier("terminal.\(terminal.id)")
        .pauseMenu(terminal)
    }
}
