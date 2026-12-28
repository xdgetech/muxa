import MuxaV2
import SwiftUI

/// Where the user's messages to a Workspace's Bot stand (ADR 0141). The host
/// knows which Project or Thread each was written in; on an older one nothing
/// shows here.
extension NextModel {
    /// What was written in the Project's page, or in the Workspace without a Project.
    func talk(at p: ProjectPlace) -> BotTalk.State? {
        talks(in: p.at).first { $0.thread == nil && $0.project == p.project }?.known
    }

    func talk(about thread: WorkThread) -> BotTalk.State? {
        guard let host = hostRef(of: thread.id), let workspace = thread.workspace else { return nil }
        return talks(in: WorkspaceBotPlace(host: host, workspace: workspace)).first { talk in
            talk.thread.map { qualify($0, host) } == thread.id
        }?.known
    }

    func talks(in at: WorkspaceBotPlace) -> [BotTalk] {
        connections[at.host]?.workspaceBots?.first { $0.workspace == at.workspace }?.talks ?? []
    }

    /// The user saw the answer; every device hides its mark.
    func readTalk(in at: WorkspaceBotPlace, project: String?, thread: String?) async {
        guard let client = connections[at.host]?.client else { return }
        do {
            try await client.workspaceRead(at.workspace, project: project, thread: thread.flatMap { resolve($0)?.1 })
        } catch {
            // Not an error to show: the mark stays, and the next look tries again.
            return
        }
    }

    /// The Thread's Tasks that work while something else in it waits for the user.
    func workingBeside(_ thread: WorkThread) -> String? {
        let ids = Set(thread.tasks.filter { !$0.isClosed }.map(\.terminal))
        let n = focusTasks.filter { ids.contains($0.id) && taskState($0) == .working }.count
        return n == 0 ? nil : n == 1 ? "1 Task working" : "\(n) Tasks working"
    }
}

extension BotTalk.State {
    var title: String {
        switch self {
        case .waiting: "Bot needs you"
        case .working: "Bot working"
        case .queued: "Bot busy, in line"
        case .unread: "New reply"
        }
    }

    /// The same in a sentence, where the answer will show.
    var sentence: String {
        switch self {
        case .waiting: "The Bot waits for you in Chat."
        case .working: "The Bot works on your message."
        case .queued: "The Bot has your message and works on something else first."
        case .unread: "The Bot answered. Open Chat to read it."
        }
    }

    var color: Color {
        switch self {
        case .waiting: TaskState.needsYou.color
        case .working: TaskState.working.color
        case .queued: Palette.textSecondary
        case .unread: Palette.accent
        }
    }
}

/// The mark of a Project's or a Thread's row.
struct BotTalkMark: View {
    let state: BotTalk.State

    var body: some View {
        HStack(spacing: 5) {
            StateDot(color: state.color, size: 7)
            Text(state.title).foregroundStyle(state.color)
        }
        .fixedSize()
    }
}

/// Why a Thread waits for the user, and which of its Tasks work meanwhile.
struct ThreadWaitLine: View {
    @Environment(NextModel.self) private var model
    let thread: WorkThread

    var body: some View {
        HStack(spacing: 6) {
            Text(model.waitReason(thread)).foregroundStyle(TaskState.needsYou.color)
            if let working = model.workingBeside(thread) {
                Text("· \(working)").foregroundStyle(TaskState.working.color)
            }
        }
        .lineLimit(1)
    }
}

/// The last message from a page and the Bot's answer, or where it stands. A tap opens the Bot's Chat.
struct BotAnswerCard: View {
    let said: String?
    let reply: String?
    let standing: String
    let id: String
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    if let said {
                        Text("You: \(said)").font(.system(size: 12.5)).foregroundStyle(Palette.textSecondary).lineLimit(1)
                    }
                    Text(reply ?? standing).font(.system(size: 14))
                        .foregroundStyle(reply == nil ? Palette.textSecondary : Palette.text)
                        .lineLimit(4)
                        .multilineTextAlignment(.leading)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold)).foregroundStyle(Palette.textTertiary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .card(radius: 12, border: true)
        .accessibilityElement(children: .combine)
        .accessibilityHint("Opens the chat")
        .accessibilityIdentifier(id)
    }
}

/// Marks the answer as read while it is on screen in a window the user looks at.
private struct ReadsBotTalk: ViewModifier {
    @Environment(NextModel.self) private var model
    #if os(macOS)
    @Environment(\.controlActiveState) private var window
    #else
    @Environment(\.scenePhase) private var scene
    #endif
    let at: WorkspaceBotPlace
    let project: String?
    let thread: String?
    let shown: Bool

    func body(content: Content) -> some View {
        content.task(id: reads) {
            if reads { await model.readTalk(in: at, project: project, thread: thread) }
        }
    }

    private var reads: Bool {
        let state = thread.map { id in model.thread(id).flatMap(model.talk(about:)) }
            ?? model.talk(at: ProjectPlace(at: at, project: project))
        return shown && looks && state == .unread
    }

    private var looks: Bool {
        #if os(macOS)
        window != .inactive
        #else
        scene == .active
        #endif
    }
}

extension View {
    /// `shown`: the answer to what was written in the Thread, else in the Project, is on screen.
    func readsBotTalk(in at: WorkspaceBotPlace, project: String?, thread: String?, shown: Bool) -> some View {
        modifier(ReadsBotTalk(at: at, project: project, thread: thread, shown: shown))
    }
}
