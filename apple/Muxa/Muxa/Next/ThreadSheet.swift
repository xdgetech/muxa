import MuxaV2
import SwiftUI

/// A Thread over another place, such as the Inbox or Focus.
struct ThreadSheet: View {
    @Environment(\.dismiss) private var dismiss
    let id: String

    var body: some View {
        NavigationStack {
            ThreadPage(id: id).toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Close") { dismiss() }.accessibilityIdentifier("thread.close")
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 480, minHeight: 520)
        #endif
    }
}

/// A Thread (ADR 0123): its Tasks, what was said, a message to the Bot about it, and Done.
struct ThreadPage: View {
    @Environment(NextModel.self) private var model
    @Environment(NextNavigation.self) private var nav
    let id: String
    @State private var log: [ThreadEntry]?

    var body: some View {
        ScrollView {
            if let thread = model.thread(id) {
                content(thread)
            } else {
                Text("This Thread is not on the host any more.").foregroundStyle(Palette.textSecondary).padding(24)
            }
        }
        .background(Palette.ground)
        .navigationTitle("Thread")
        .inlineTitle()
        .task { await model.refreshWorkspaces() }
        .task(id: model.threadsChanged(id)) { log = await model.threadLog(id) ?? log }
    }

    private func content(_ thread: WorkThread) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text(thread.title)
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(Palette.text)
                    .accessibilityIdentifier("thread.title")
                Text([thread.workspace, thread.isDone ? "Done" : "Open"].compactMap { $0 }.joined(separator: " · "))
                    .font(.system(size: 13))
                    .foregroundStyle(Palette.textSecondary)
                    .accessibilityIdentifier("thread.state")
            }
            project(of: thread)
            let waits = model.waits(of: thread)
            ThreadWaiting(thread: thread, waits: waits)
            if waits.count > 0 { requestError }
            if let plan = thread.plan, plan.answer != nil { planSection(plan, of: thread, answers: waits.plan || thread.isDone) }
            // The Bot works on open Threads only; a new Task opens a done one again.
            if !thread.isDone, let place = place(thread) { BotMessageField(target: .thread(place, thread)) }
            HStack(spacing: 10) {
                if thread.isDone {
                    Button("New Task", systemImage: "plus") {
                        nav.leaveThread(.newTask(TaskSeed(workspace: thread.workspace, host: model.hostRef(of: thread.id), thread: thread)))
                    }
                    .buttonStyle(FilledButtonStyle())
                    .accessibilityIdentifier("thread.newtask")
                }
                Button(thread.isDone ? "Open Again" : "Mark Done") {
                    Task { await model.setThread(id, done: !thread.isDone) }
                }
                .buttonStyle(QuietButtonStyle())
                .accessibilityIdentifier("thread.done")
            }
            if waits.count == 0 { requestError }
            if let plan = thread.plan, plan.answer == nil { planSection(plan, of: thread, answers: false) }
            if !thread.tasks.isEmpty {
                section("Tasks") {
                    ForEach(Array(thread.tasks.enumerated()), id: \.offset) { task($0.element) }
                }
            }
            if let log, !log.isEmpty {
                section("History") {
                    // Up to 200 long entries.
                    LazyVStack(alignment: .leading, spacing: 10) {
                        ForEach(Array(log.enumerated()), id: \.offset) { entry($0.element, in: thread) }
                    }
                }
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private var requestError: some View {
        if let error = model.requestError {
            Text(error).font(.system(size: 13)).foregroundStyle(Theme.failure).accessibilityIdentifier("thread.error")
        }
    }

    /// The Project the Thread's next Tasks get their memory from (ADR 0126).
    @ViewBuilder private func project(of thread: WorkThread) -> some View {
        let all = model.projects(for: thread)
        if !all.isEmpty || thread.project != nil {
            Menu {
                Picker("Project", selection: Binding(
                    get: { thread.project },
                    set: { to in Task { await model.moveThread(id, to: to) } })) {
                    Text("No Project").tag(String?.none)
                    ForEach(all) { Text($0.name).tag(Optional($0.name)) }
                    // Removed in Settings; the Thread keeps the name.
                    if let gone = thread.project, !all.contains(where: { $0.name == gone }) {
                        Text("\(gone) (removed)").tag(Optional(gone))
                    }
                }
                .pickerStyle(.inline)
            } label: {
                Label(thread.project ?? "No Project", systemImage: "folder")
                    .font(.system(size: 14))
                    .frame(minHeight: minTouch)
            }
            .fixedSize()
            .accessibilityIdentifier("thread.project")
        }
    }

    /// `answers` is false when the plan's item above has the button.
    private func planSection(_ plan: ThreadPlan, of thread: WorkThread, answers: Bool) -> some View {
        section("Plan") {
            PlanSteps(plan: plan)
            if plan.isOpen {
                HStack(spacing: 10) {
                    if answers, let answer = plan.answer {
                        Button(answer) { Task { _ = await model.approvePlan(thread) } }
                            .buttonStyle(FilledButtonStyle())
                            .accessibilityIdentifier("plan.approve")
                    }
                    Button("Stop Plan") { Task { _ = await model.stopPlan(thread.id) } }
                        .buttonStyle(QuietButtonStyle())
                        .accessibilityIdentifier("plan.stop")
                }
            }
        }
    }

    private func place(_ thread: WorkThread) -> WorkspaceBotPlace? {
        guard let workspace = thread.workspace, let host = model.hostRef(of: thread.id) else { return nil }
        return WorkspaceBotPlace(host: host, workspace: workspace)
    }

    private func section(_ title: String, @ViewBuilder rows: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.system(size: 13)).foregroundStyle(Palette.textSecondary)
            rows()
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .card(radius: 12, border: true)
    }

    /// A Task whose agent is live or paused opens; the others only have their title.
    @ViewBuilder private func task(_ t: ThreadTask) -> some View {
        let agent = model.focusTasks.first { $0.id == t.terminal }
        let state = agent.map(model.taskState)
        Button { if let agent { nav.leaveThread(.open(agent)) } } label: {
            HStack(spacing: 10) {
                StateDot(color: state?.color ?? Palette.textTertiary)
                Text(t.title).foregroundStyle(Palette.text).multilineTextAlignment(.leading)
                Spacer(minLength: 8)
                Text(t.isClosed ? "closed" : state?.title.lowercased() ?? "ended")
                    .font(.system(size: 12.5))
                    .foregroundStyle(state?.color ?? Palette.textTertiary)
            }
            .frame(minHeight: 36)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(agent == nil)
        .accessibilityElement(children: .combine)
        .accessibilityValue(state == .paused ? "paused" : "")
        .accessibilityIdentifier("thread.task.\(t.terminal)")
        .contextMenu { if let agent, agent.isTaskAgent { PauseMenuItems(terminal: agent, showsThread: false) } }
    }

    private func entry(_ e: ThreadEntry, in thread: WorkThread) -> some View {
        let title = thread.tasks.count > 1 ? thread.tasks.first { $0.terminal == e.terminal }?.title : nil
        let when = Date(timeIntervalSince1970: TimeInterval(e.at)).formatted(.relative(presentation: .named))
        return VStack(alignment: .leading, spacing: 2) {
            Text([e.heading, title, when].compactMap { $0 }.joined(separator: " · "))
                .font(.system(size: 12))
                .foregroundStyle(Palette.textTertiary)
            if let text = e.text, !text.isEmpty {
                MarkdownText(text: text, size: 14, lineBreaks: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        // A container, so the text's links stay in reach.
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("thread.log.\(e.kind)")
    }
}

extension ThreadEntry {
    /// The entry's kind in words; a kind a newer host added stays as it is.
    var heading: String {
        switch kind {
        case "task": "Task started"
        case "review": "Review asked"
        case "reply": "You replied"
        case "message": "You wrote to the Bot"
        case "bot-reply": "The Bot replied"
        case "plan": "The Bot proposed a plan"
        case "plan-approved": "You approved the plan"
        case "plan-stopped": "You stopped the plan"
        case "accepted": "Step accepted"
        case "failed": "Step failed"
        case "asked": "The Bot asked you"
        case "approved": "Approved"
        case "closed": "Closed"
        default: kind
        }
    }
}

/// Opens the Thread of a Task's agent, from a menu; nothing on a host without Threads.
struct ThreadButton: View {
    @Environment(NextModel.self) private var model
    @Environment(NextNavigation.self) private var nav
    let terminal: String

    var body: some View {
        if let thread = model.thread(of: terminal) {
            Button("Show Thread", systemImage: "text.bubble") { nav.thread = ThreadLink(id: thread.id) }
        }
    }
}

/// The title over a Thread's Tasks in a list; it opens the Thread.
struct ThreadHeader: View {
    @Environment(NextNavigation.self) private var nav
    let thread: WorkThread
    var size: CGFloat = 13.5

    var body: some View {
        Button { nav.thread = ThreadLink(id: thread.id) } label: {
            HStack(spacing: 7) {
                Image(systemName: "text.bubble").font(.system(size: size - 2))
                Text(thread.title).font(.system(size: size, weight: .medium)).lineLimit(1)
                Spacer(minLength: 4)
            }
            .foregroundStyle(Palette.textSecondary)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Thread \(thread.title)")
        .accessibilityIdentifier("thread.\(thread.id)")
    }
}
