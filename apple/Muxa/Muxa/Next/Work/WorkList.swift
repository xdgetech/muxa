import MuxaV2
import SwiftUI

/// Projects (ADR 0128): the Projects of every Workspace, each with the Threads
/// that wait for the user or for the Bot, and a message whose place the host finds. The phone
/// and the tablet show the picked Project or Thread their own way; the Mac has
/// a tree instead (`ProjectSidebar`).
struct WorkList: View {
    @Environment(NextModel.self) private var model
    /// Marks what shows beside the list; false on a phone.
    var showsPicked = false

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if model.workPlaces.isEmpty {
                        Text("This host has no Workspace yet. Add one in Settings.").foregroundStyle(Palette.textSecondary)
                    }
                    ForEach(model.projectGroups) { ProjectCard(group: $0, showsPicked: showsPicked) }
                    if !model.workPlaces.isEmpty { newProject }
                    WorkOthers()
                }
                .padding(.horizontal, 12)
                .padding(.top, 8)
                .padding(.bottom, 16)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .accessibilityIdentifier("work.list")
            WorkMessages()
        }
        .task { await model.refreshWorkspaces() }
    }

    private var newProject: some View {
        NewProjectButton()
            .buttonStyle(.plain)
            .font(.system(size: 14))
            .foregroundStyle(Palette.accent)
            .frame(minHeight: minTouch)
            .contentShape(Rectangle())
    }
}

/// The message whose place the host finds, under what became of the last ones.
struct WorkMessages: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            FilingRows()
            BotMessageField(target: .anywhere)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .top) { Rectangle().fill(Palette.border).frame(height: 1) }
    }
}

/// Opens the settings of a Workspace, where its Projects are made.
struct NewProjectButton: View {
    @Environment(NextModel.self) private var model
    @Environment(NextNavigation.self) private var nav
    #if os(macOS)
    @Environment(\.openSettings) private var openSettings
    #endif

    var body: some View {
        let places = model.workPlaces
        Group {
            if let only = places.first, places.count == 1 {
                Button("New Project", systemImage: "plus") { settings(only) }
            } else {
                Menu("New Project", systemImage: "plus") {
                    ForEach(places, id: \.self) { p in Button("In \(model.workTitle(p))") { settings(p) } }
                }
                .menuStyle(.button)
                .fixedSize()
            }
        }
        .accessibilityIdentifier("work.newproject")
    }

    private func settings(_ p: WorkspaceBotPlace) {
        model.openSettings(of: p, nav)
        #if os(macOS)
        openSettings()
        #endif
    }
}

/// A Project of the list: its name opens its page, and what waits for the user is one tap away.
private struct ProjectCard: View {
    @Environment(NextModel.self) private var model
    @Environment(NextNavigation.self) private var nav
    let group: ProjectGroup
    let showsPicked: Bool

    var body: some View {
        let waiting = group.threads.filter { model.workState($0) == .needsYou || model.talk(about: $0) != nil }
        VStack(spacing: 0) {
            Button { nav.openProject(group.place) } label: {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(model.title(group.place)).font(.system(size: 16, weight: .semibold)).foregroundStyle(Palette.text)
                        if !about.isEmpty {
                            Text(about).lineLimit(2).multilineTextAlignment(.leading)
                        }
                        Text(group.threads.isEmpty ? "Nothing open" : "\(group.threads.count) open")
                    }
                    .font(.system(size: 13))
                    .foregroundStyle(Palette.textSecondary)
                    Spacer(minLength: 6)
                    if let talk = model.talk(at: group.place) { BotTalkMark(state: talk).font(.system(size: 12.5)) }
                    Image(systemName: "chevron.right").font(.system(size: 12, weight: .semibold)).foregroundStyle(Palette.textTertiary)
                }
                .padding(14)
                .background(isPicked ? Palette.rowSelected : .clear)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("work.project.\(group.place.tag)")
            ForEach(waiting) { t in
                Divider().overlay(Palette.divider)
                WorkThreadRow(thread: t, id: "work.thread.\(t.id)", picked: showsPicked && !nav.focus && t.id == nav.workThread) { nav.openThread(t.id) }
            }
        }
        .card(border: true)
    }

    private var isPicked: Bool { showsPicked && !nav.focus && nav.workThread == nil && nav.workProject == group.place }

    private var about: String {
        [model.workspaceLabel(group.place), group.spec?.description].compactMap { $0 }.joined(separator: " · ")
    }
}

/// The Threads of a Project's page.
struct ThreadCard: View {
    @Environment(NextNavigation.self) private var nav
    let threads: [WorkThread]

    var body: some View {
        VStack(spacing: 0) {
            ForEach(Array(threads.enumerated()), id: \.element.id) { i, t in
                if i > 0 { Divider().overlay(Palette.divider) }
                WorkThreadRow(thread: t, id: "project.thread.\(t.id)", picked: false) { nav.openThread(t.id, from: nav.workProject) }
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
    /// Names the row: a tablet can show a Thread in the list and on the page.
    let id: String
    let picked: Bool
    let open: () -> Void

    var body: some View {
        let state = model.workState(thread)
        Button(action: open) {
            HStack(spacing: 10) {
                StateDot(color: state.color)
                VStack(alignment: .leading, spacing: 2) {
                    Text(thread.title).foregroundStyle(Palette.text).lineLimit(2).multilineTextAlignment(.leading)
                    if state == .needsYou {
                        ThreadWaitLine(thread: thread).font(.system(size: 12.5))
                    }
                    if let detail {
                        Text(detail).font(.system(size: 12)).foregroundStyle(Palette.textTertiary).lineLimit(1)
                    }
                }
                .padding(.vertical, 8)
                Spacer(minLength: 6)
                if let talk = model.talk(about: thread) {
                    BotTalkMark(state: talk).font(.system(size: 12.5))
                } else if state != .needsYou {
                    // Otherwise the reason says it already.
                    Text(state.title.lowercased()).font(.system(size: 12.5)).foregroundStyle(state.color)
                }
            }
            .padding(.horizontal, 14)
            .frame(minHeight: minTouch)
            .background(picked ? Palette.rowSelected : .clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .staleDimmed(thread.id)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(id)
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
