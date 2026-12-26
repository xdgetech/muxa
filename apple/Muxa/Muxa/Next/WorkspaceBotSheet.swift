import MuxaV2
import SwiftUI

/// The Workspace Bot (ADR 0124): one lasting talk per Workspace. The user
/// writes what they want; the Bot starts a Task or replies to one, and the
/// strip above the talk shows what it did.
struct WorkspaceBotSheet: View {
    @Environment(NextModel.self) private var model
    @Environment(NextNavigation.self) private var nav
    @Environment(\.dismiss) private var dismiss
    @State private var place: WorkspaceBotPlace?
    /// Stays picked until the user changes it: an answer to the Bot's question is about the same Thread.
    @State private var thread: String?
    @State private var chat: UInt32?
    @State private var draft = ""
    @State private var sending = false
    @State private var terminalShown = false
    @AppStorage("workspacebot.last") private var last = ""

    init(link: WorkspaceBotLink) {
        _place = State(initialValue: link.place)
        _thread = State(initialValue: link.thread)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if let place {
                    pickers(place)
                    WorkspaceBotActions(place: place)
                    talk(place)
                } else {
                    Text("This host has no Workspace yet.").foregroundStyle(Palette.textSecondary).padding(24)
                    Spacer()
                }
            }
            .background(Palette.ground)
            .navigationTitle("Workspace Bot")
            .inlineTitle()
            .navigationDestination(isPresented: $terminalShown) { terminal }
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Close") { dismiss() }.accessibilityIdentifier("workspacebot.close")
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 560, minHeight: 620)
        #endif
        .onAppear {
            if place == nil {
                let all = model.workspaceBotPlaces
                place = all.first { key($0) == last } ?? all.first
            }
        }
        .onChange(of: place) { _, now in if let now { last = key(now) } }
    }

    private func key(_ p: WorkspaceBotPlace) -> String { "\(p.host.stable)/\(p.workspace)" }

    private func pickers(_ place: WorkspaceBotPlace) -> some View {
        HStack(spacing: 8) {
            Menu {
                ForEach(model.workspaceBotPlaces, id: \.self) { p in
                    Button(title(p)) {
                        guard p != place else { return }
                        self.place = p
                        thread = nil
                    }
                }
            } label: { chip(title(place), "folder") }
                .accessibilityIdentifier("workspacebot.workspace")
            Menu {
                Button("Let the Bot pick") { thread = nil }
                ForEach(model.openThreads(in: place)) { t in
                    Button(t.title) { thread = t.id }
                }
            } label: { chip(thread.flatMap { model.thread($0)?.title } ?? "Any Thread", "text.bubble") }
                .accessibilityIdentifier("workspacebot.thread")
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private func title(_ p: WorkspaceBotPlace) -> String {
        model.showsMarks ? "\(p.workspace) · \(model.title(p.host))" : p.workspace
    }

    private func chip(_ text: String, _ icon: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon).font(.system(size: 12))
            Text(text).lineLimit(1)
            Image(systemName: "chevron.down").font(.system(size: 10, weight: .semibold))
        }
        .font(.system(size: 13.5))
        .foregroundStyle(Palette.text)
        .padding(.horizontal, 10)
        .frame(minHeight: 32)
        .background(Palette.raised, in: RoundedRectangle(cornerRadius: 8))
    }

    @ViewBuilder private func talk(_ place: WorkspaceBotPlace) -> some View {
        if let bot = model.workspaceBot(in: place) {
            ChatView(terminal: bot, chat: $chat, draft: $draft, focusesOnOpen: true,
                     deliver: { await model.tellWorkspaceBot($0, in: place, thread: thread) },
                     openTerminal: { terminalShown = true })
                .chatLink(bot.id, chat: $chat)
                .id(bot.id)
        } else {
            first(place)
        }
    }

    /// Before the first message, or when the Bot's agent ended: the message starts it.
    private func first(_ place: WorkspaceBotPlace) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Write what you want done in \(place.workspace), such as “The login fails after an hour”. The Bot starts a Task for it, or tells the Task that works on it. You review the result in the Inbox.")
                .font(.system(size: 14))
                .foregroundStyle(Palette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                TextField("Message the Workspace Bot", text: $draft, axis: .vertical)
                    .lineLimit(2...8)
                    .textFieldStyle(.plain)
                    .returnSends($draft) { send(place) }
                    .padding(.horizontal, 4)
                    .fieldWell(radius: 12)
                    .accessibilityIdentifier("workspacebot.field")
                SendButton(disabled: line.isEmpty || sending) { send(place) }
                    .accessibilityIdentifier("workspacebot.send")
            }
            if let error = model.requestError {
                Text(error).font(.system(size: 13)).foregroundStyle(Theme.failure)
                    .accessibilityIdentifier("workspacebot.error")
            }
            Spacer()
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var line: String { draft.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func send(_ place: WorkspaceBotPlace) {
        let text = line
        guard !text.isEmpty, !sending else { return }
        sending = true
        Task {
            defer { sending = false }
            if await model.tellWorkspaceBot(text, in: place, thread: thread) { draft = "" }
        }
    }

    /// The Bot's own terminal, for a choice Chat cannot show.
    @ViewBuilder private var terminal: some View {
        if let bot = place.flatMap(model.workspaceBot) {
            TerminalPane(terminal: bot, active: true)
                .navigationTitle("Terminal")
                .inlineTitle()
        }
    }
}

/// The Bot's last actions: each Task it started or replied to, with Open and
/// Close, or why the host refused.
private struct WorkspaceBotActions: View {
    @Environment(NextModel.self) private var model
    @Environment(NextNavigation.self) private var nav
    let place: WorkspaceBotPlace
    @State private var closing: MuxaV2.Terminal?
    @State private var wouldLoseWork: (task: MuxaV2.Terminal, why: String)?

    /// The newest ones; the Thread has the whole history.
    private let shown = 3

    var body: some View {
        let actions = Array(model.workspaceBotActions(in: place).prefix(shown).reversed())
        VStack(spacing: 0) {
            ForEach(Array(actions.enumerated()), id: \.offset) { row($0.element) }
        }
        .padding(.horizontal, 14)
        .confirmationDialog("Close “\(closing?.title ?? "")”?", isPresented: isSet($closing), titleVisibility: .visible,
                            presenting: closing) { t in
            Button("Close Task", role: .destructive) { close(t, force: false) }
                .accessibilityIdentifier("closetask.confirm")
        } message: { _ in Text("Its agent stops and its worktree is removed.") }
        .alert("Remove the worktree anyway?", isPresented: Binding(get: { wouldLoseWork != nil }, set: { if !$0 { wouldLoseWork = nil } }),
               presenting: wouldLoseWork) { lost in
            Button("Remove Anyway", role: .destructive) { close(lost.task, force: true) }
            Button("Cancel", role: .cancel) {}
        } message: { Text($0.why) }
    }

    private func isSet(_ t: Binding<MuxaV2.Terminal?>) -> Binding<Bool> {
        Binding(get: { t.wrappedValue != nil }, set: { if !$0 { t.wrappedValue = nil } })
    }

    private func row(_ a: WorkspaceBotAction) -> some View {
        let task = a.terminal.flatMap { id in model.focusTasks.first { $0.id == id } }
        return HStack(spacing: 10) {
            StateDot(color: a.error == nil ? task.map(model.taskState)?.color ?? Palette.textTertiary : Theme.failure)
            VStack(alignment: .leading, spacing: 2) {
                Text(a.heading).font(.system(size: 13.5)).foregroundStyle(Palette.text).lineLimit(2)
                if let error = a.error {
                    Text(error).font(.system(size: 12.5)).foregroundStyle(Theme.failure)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("workspacebot.action.\(a.kind)")
            Spacer(minLength: 6)
            if let task {
                Button("Open") { nav.leaveWorkspaceBot(.open(task)) }
                    .buttonStyle(QuietButtonStyle())
                    .accessibilityIdentifier("workspacebot.open.\(task.id)")
                if a.kind == "start-task" {
                    Button("Close") { closing = task }
                        .buttonStyle(QuietButtonStyle())
                        .accessibilityIdentifier("workspacebot.closetask.\(task.id)")
                }
            }
        }
        .padding(.vertical, 6)
    }

    private func close(_ t: MuxaV2.Terminal, force: Bool) {
        Task {
            if let why = await model.closeTask(t.id, force: force) { wouldLoseWork = (t, why) }
        }
    }
}

extension WorkspaceBotAction {
    /// What the Bot did, in words; a kind a newer host added stays as it is.
    var heading: String {
        switch (kind, error) {
        case ("start-task", nil): "Started “\(title)”"
        case ("reply", nil): "Replied to “\(title)”"
        case ("start-task", _): "Did not start “\(title)”"
        case ("reply", _): "Did not reply to “\(title)”"
        case ("plan", nil): "Proposed a plan: “\(title)”"
        case ("accept", nil): "Accepted “\(title)”"
        case ("change", nil): "Asked for a change in “\(title)”"
        case ("ask", nil): "Asks you about “\(title)”"
        case ("report", nil): "Finished “\(title)”"
        default: "\(kind) \(title)"
        }
    }
}

/// Opens the Workspace Bot; nothing while no host has one.
struct WorkspaceBotButton: View {
    @Environment(NextModel.self) private var model
    @Environment(NextNavigation.self) private var nav

    var body: some View {
        if !model.workspaceBotPlaces.isEmpty {
            Button("Message the Workspace Bot", systemImage: "bubble.left.and.text.bubble.right") {
                nav.workspaceBot = WorkspaceBotLink()
            }
            .accessibilityIdentifier("workspacebot.open")
        }
    }
}
