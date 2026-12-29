import MuxaV2
import SwiftUI

/// A Thread (ADR 0123, 0132): what happened last, its outputs, and how to decide
/// at the bottom; then the plan, the Tasks and what was said.
struct ThreadPage: View {
    @Environment(NextModel.self) private var model
    @Environment(NextNavigation.self) private var nav
    let id: String
    @State private var record: ThreadRecord?
    @State private var pickedID: String?
    @State private var chatShown = false
    /// The Task picked in Chat, also when a resize moves Chat between the column and the sheet.
    @State private var chatTask: String?
    /// The page, without the Chat column, has the width for the wide layout.
    @State private var roomy = false
    private static let wideWidth: CGFloat = 560
    #if os(macOS)
    /// The window has room for Chat beside the page.
    @State private var hasColumn = false
    #endif
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var size
    #endif

    var body: some View {
        Group {
            if let thread = model.thread(id) {
                page(thread)
            } else {
                Text("This Thread is not on the host any more.").foregroundStyle(Palette.textSecondary).padding(24)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }
        }
        .background(Palette.ground)
        #if os(macOS)
        .onGeometryChange(for: Bool.self) { $0.size.width >= ChatWidth.minTotal } action: { hasColumn = $0 }
        #endif
        .navigationTitle("Thread")
        .inlineTitle()
        .task { await model.refreshWorkspaces() }
        .task(id: model.threadsChanged(id)) { record = await model.threadRecord(id) ?? record }
    }

    private func page(_ thread: WorkThread) -> some View {
        let cards = model.cards(of: thread)
        // What waited is gone once it is answered; then the first of the rest is next.
        let draft = model.drafts[.thread(id)]
        let card = model.card(about: draft.topic, in: cards) ?? cards.first { $0.id == pickedID } ?? cards[0]
        // Not a safe area inset: accessibility would hit the text that scrolls under it.
        let main = VStack(spacing: 0) {
            ScrollView { content(thread, cards, card, draft) }
            botTalk(thread)
            ThreadDock(thread: thread, card: card, draft: draft, wide: wide)
        }
        .onGeometryChange(for: Bool.self) { $0.size.width >= Self.wideWidth } action: { roomy = $0 }
        let chat = ThreadChat(thread: thread, start: model.agentID(of: card), picked: $chatTask) { chatShown = false }
        return Group {
            #if os(macOS)
            ChatSplit(page: main, chat: chatShown && hasColumn ? chat : nil)
            #else
            main
            #endif
        }
        .sheet(isPresented: Binding(get: { chatShown && !hasColumn }, set: { if !$0 { chatShown = false } })) {
            chat
                #if os(macOS)
                .frame(minWidth: 480, minHeight: 560)
                #endif
        }
        .onChange(of: chatShown) { if !chatShown { chatTask = nil } }
    }

    /// Where a message to the Bot about this Thread stands (ADR 0141); its Chat has the answer.
    @ViewBuilder private func botTalk(_ thread: WorkThread) -> some View {
        if let talk = model.talk(about: thread), let place = model.botPlace(of: thread) {
            BotAnswerCard(said: nil, reply: nil, standing: talk.sentence, id: "thread.answer") {
                nav.leaveThread(.workspaceBot(WorkspaceBotLink(place: place, thread: thread.id)))
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 8)
        }
    }

    private func content(_ thread: WorkThread, _ cards: [ThreadTopic], _ card: ThreadTopic, _ draft: MessageDraft) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            ThreadHeading(thread: thread, card: card, wide: wide, chatShown: $chatShown)
            ThreadCards(thread: thread, cards: cards, record: record, picked: card,
                        waits: model.waits(of: thread).count) { picked in
                pickedID = picked.id
                // The text goes with the pick.
                if draft.topic != nil { draft.topic = model.topic(of: picked) }
            }
            ThreadOutputs(thread: thread, card: card, record: record, draft: draft, wide: wideOutput)
                .id(id)
            if let plan = thread.plan, plan.answer == nil || thread.isDone { planSection(plan, of: thread) }
            if !thread.tasks.isEmpty {
                section("Tasks") {
                    ForEach(Array(thread.tasks.enumerated()), id: \.offset) { ThreadTaskRow(task: $0.element) }
                }
            }
            if let log = record?.log, !log.isEmpty {
                section("History") {
                    ThreadHistory(log: log, thread: thread).id(id)
                }
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    #if os(iOS)
    private let hasColumn = false
    #endif

    /// Room for the header's buttons and for the main button beside the field.
    private var wide: Bool {
        #if os(macOS)
        roomy
        #else
        size == .regular && roomy
        #endif
    }

    /// An open output has a sheet of its own: on the Mac as large as the window, whatever Chat leaves the page.
    private var wideOutput: Bool {
        #if os(macOS)
        true
        #else
        wide
        #endif
    }

    private func planSection(_ plan: ThreadPlan, of thread: WorkThread) -> some View {
        section("Plan") {
            PlanSteps(plan: plan)
            if plan.isOpen {
                Button("Stop Plan") { Task { _ = await model.stopPlan(thread.id) } }
                    .buttonStyle(QuietButtonStyle())
                    .accessibilityIdentifier("plan.stop")
            }
        }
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
}

/// The title with the page's own actions: beside it, or in the menu of a phone.
private struct ThreadHeading: View {
    @Environment(NextModel.self) private var model
    @Environment(NextNavigation.self) private var nav
    let thread: WorkThread
    let card: ThreadTopic
    let wide: Bool
    @Binding var chatShown: Bool
    @State private var closing = ThreadClosing()

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(thread.title)
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(Palette.text)
                        .accessibilityIdentifier("thread.title")
                    Text([thread.workspace, state].compactMap { $0 }.joined(separator: " · "))
                        .font(.system(size: 13))
                        .foregroundStyle(Palette.textSecondary)
                        .accessibilityIdentifier("thread.state")
                }
                Spacer(minLength: 0)
                if wide {
                    openTask.buttonStyle(QuietButtonStyle())
                    if !thread.isDone { markDone.buttonStyle(QuietButtonStyle()) }
                }
                Button("Chat") { chatShown.toggle() }
                    .buttonStyle(QuietButtonStyle())
                    .accessibilityIdentifier("thread.chat")
                more
            }
            project
        }
        .asksBeforeClosing(thread, closing, model)
    }

    private var state: String {
        if closing.closing { return "Closing…" }
        return thread.isDone ? "Done" : "Open"
    }

    private var more: some View {
        Menu {
            if !wide {
                openTask
                if !thread.isDone { markDone }
            }
            if let place = model.botPlace(of: thread) {
                Button("Open the Bot's Chat", systemImage: "bubble.left.and.text.bubble.right") {
                    nav.leaveThread(.workspaceBot(WorkspaceBotLink(place: place, thread: thread.id)))
                }
                .accessibilityIdentifier("thread.openchat")
            }
            if !thread.isDone {
                Button("New Task", systemImage: "plus") { nav.leaveThread(.newTask(model.taskSeed(in: thread))) }
                    .accessibilityIdentifier("thread.newtask")
            }
        } label: {
            Image(systemName: "ellipsis").accessibilityLabel("More")
        }
        .buttonStyle(RaisedIconStyle())
        .accessibilityIdentifier("thread.more")
    }

    /// The picked card's Task, or the newest one that still opens.
    @ViewBuilder private var openTask: some View {
        let ids = [model.agentID(of: card)].compactMap { $0 } + thread.tasks.reversed().map(\.terminal)
        if let agent = ids.lazy.compactMap({ id in model.focusTasks.first { $0.id == id } }).first {
            Button("Open Task", systemImage: "terminal") { nav.leaveThread(.open(agent)) }
                .accessibilityIdentifier("thread.opentask")
        }
    }

    private var markDone: some View {
        Button("Mark Done", systemImage: "checkmark") { closing.markDone(thread, model) }
            .disabled(closing.closing)
            .accessibilityIdentifier("thread.done")
    }

    /// The Project the Thread's next Tasks get their memory from (ADR 0126).
    @ViewBuilder private var project: some View {
        let all = model.projects(for: thread)
        if !all.isEmpty || thread.project != nil {
            Menu {
                Picker("Project", selection: Binding(
                    get: { thread.project },
                    set: { to in Task { await model.moveThread(thread.id, to: to) } })) {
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
}

/// A Task whose agent is live or paused opens; the others only have their title.
private struct ThreadTaskRow: View {
    @Environment(NextModel.self) private var model
    @Environment(NextNavigation.self) private var nav
    let task: ThreadTask

    var body: some View {
        let agent = model.focusTasks.first { $0.id == task.terminal }
        let state = agent.map(model.taskState)
        Button { if let agent { nav.leaveThread(.open(agent)) } } label: {
            HStack(spacing: 10) {
                StateDot(color: state?.color ?? Palette.textTertiary)
                Text(task.title).foregroundStyle(Palette.text).multilineTextAlignment(.leading)
                Spacer(minLength: 8)
                Text(task.isClosed ? "closed" : state?.title.lowercased() ?? "ended")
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
        .accessibilityIdentifier("thread.task.\(task.terminal)")
        .contextMenu { if let agent, agent.isTaskAgent { PauseMenuItems(terminal: agent, showsThread: false) } }
    }
}
