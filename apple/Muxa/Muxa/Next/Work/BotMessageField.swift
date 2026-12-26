import MuxaV2
import SwiftUI

/// Where a line to a Workspace's Bot goes.
enum MessageTarget: Equatable {
    /// The host finds the place (ADR 0128).
    case anywhere
    case project(ProjectPlace)
    case thread(WorkspaceBotPlace, WorkThread)
}

/// A line to a Workspace's Bot (ADR 0127, 0128). Its menu has New Task, and the
/// Bot's chat where the place is known. On a host without Workspace Bots only
/// New Task is there.
struct BotMessageField: View {
    @Environment(NextModel.self) private var model
    @Environment(NextNavigation.self) private var nav
    let target: MessageTarget
    /// The host that finds the place, when several can.
    @AppStorage("projects.host") private var lastHost = ""
    @State private var text = ""
    @State private var sending = false
    @State private var sent = false
    @State private var error: String?
    @FocusState private var focused: Bool

    var body: some View {
        if canWrite {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    menu
                    TextField(prompt, text: $text, axis: .vertical)
                        .lineLimit(1...6)
                        .textFieldStyle(.plain)
                        .focused($focused)
                        .returnSends($text) { send() }
                        .padding(.horizontal, 4)
                        .fieldWell(radius: 12)
                        .accessibilityIdentifier("\(part).field")
                    SendButton(disabled: line.isEmpty || sending, action: send).accessibilityIdentifier("\(part).send")
                }
                if target == .anywhere, model.writableHosts.count > 1 { hosts }
                if sent, showsSent {
                    HStack(spacing: 10) {
                        Text("The Bot has your message.").foregroundStyle(Palette.textSecondary)
                        if thread != nil { Button("Open Chat", action: openChat).accessibilityIdentifier("\(part).chat") }
                    }
                    .font(.system(size: 13))
                }
                if let error {
                    Text(error).font(.system(size: 13)).foregroundStyle(Theme.failure).accessibilityIdentifier("\(part).error")
                }
            }
            .onChange(of: nav.writeRequest, initial: true) { _, _ in if target == .anywhere, nav.takeWriteRequest() { focused = true } }
        } else {
            Button("New Task", systemImage: "plus", action: newTask)
                .buttonStyle(QuietButtonStyle())
                .disabled(!model.isConnected)
                .accessibilityIdentifier(newTaskID)
        }
    }

    private var menu: some View {
        Menu {
            if target != .anywhere {
                Button("Open the Bot's Chat", systemImage: "bubble.left.and.text.bubble.right", action: openChat)
                    .accessibilityIdentifier("\(part).openchat")
            }
            Button("New Task", systemImage: "plus", action: newTask).accessibilityIdentifier(newTaskID)
        } label: {
            Image(systemName: "plus").frame(minWidth: minTouch, minHeight: minTouch).contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .foregroundStyle(Palette.textSecondary)
        .fixedSize()
        .accessibilityLabel("More")
        .accessibilityIdentifier("\(part).more")
    }

    /// The host that finds the place: its Workspaces are the ones it knows.
    private var hosts: some View {
        Menu {
            ForEach(model.writableHosts, id: \.self) { h in Button(model.title(h)) { lastHost = h.stable } }
        } label: {
            Label("On \(host.map(model.title) ?? "")", systemImage: "desktopcomputer").font(.system(size: 13))
        }
        .fixedSize()
        .accessibilityIdentifier("\(part).host")
    }

    private var host: HostRef? {
        let all = model.writableHosts
        return all.first { $0.stable == lastHost } ?? all.first
    }

    private var place: WorkspaceBotPlace? {
        switch target {
        case .anywhere: nil
        case .project(let p): p.at
        case .thread(let p, _): p
        }
    }

    private var thread: WorkThread? { if case .thread(_, let t) = target { t } else { nil } }

    private var canWrite: Bool {
        guard let place else { return host != nil }
        return model.workspaceBotPlaces.contains(place)
    }

    private var prompt: String {
        switch target {
        case .anywhere: "Write what you want done"
        case .project(let p): "Write what you want done in \(model.title(p))"
        case .thread: "Write about this Thread"
        }
    }

    /// The list and a Project's page show what became of the message
    /// themselves, unless the host has no filings.
    private var showsSent: Bool {
        thread != nil || (target == .anywhere && !(host.map(model.hasFilings) ?? false))
    }

    /// Names the field's parts: a tablet shows the list's, a Project's or a Thread's together.
    private var part: String {
        switch target {
        case .anywhere: "work"
        case .project: "project"
        case .thread: "thread"
        }
    }
    private var newTaskID: String { target == .anywhere ? "home.newtask" : "\(part).newtask" }
    private var line: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func newTask() {
        var seed = TaskSeed(workspace: place?.workspace, host: place?.host, thread: thread)
        if case .project(let p) = target { seed.project = p.project }
        nav.leaveThread(.newTask(seed))
    }

    private func openChat() {
        switch target {
        case .anywhere: break
        case .project: nav.projectPart = .chat
        case .thread(let place, let thread): nav.leaveThread(.workspaceBot(WorkspaceBotLink(place: place, thread: thread.id)))
        }
    }

    private func send() {
        let message = line
        guard !message.isEmpty, !sending else { return }
        sending = true
        error = nil
        Task {
            defer { sending = false }
            sent = await deliver(message)
            if sent {
                text = ""
                // Where it went shows above the field, where the keyboard leaves little room.
                if target == .anywhere { focused = false }
            } else {
                error = model.requestError ?? "The message was not sent."
            }
        }
    }

    private func deliver(_ message: String) async -> Bool {
        switch target {
        case .anywhere:
            guard let host else { return false }
            return await model.fileMessage(message, on: host)
        case .project(let p): return await model.tellWorkspaceBot(message, in: p.at, thread: nil, project: p.project)
        case .thread(let place, let thread): return await model.tellWorkspaceBot(message, in: place, thread: thread.id)
        }
    }
}
