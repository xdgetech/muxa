import Foundation

/// The demo's Workspace Bot (ADR 0124): a fixed rule in place of the model.
/// A message about a picked Thread goes to its open Task; any other starts one.
struct DemoWorkspaceBot {
    private(set) var bots: [WorkspaceBot] = []
    /// The chat entries' ids.
    private var entries = 0

    mutating func acted(_ workspace: String, _ action: WorkspaceBotAction) {
        if let at = bots.firstIndex(where: { $0.workspace == workspace }) {
            bots[at].actions.append(action)
        } else {
            bots.append(WorkspaceBot(workspace: workspace, actions: [action]))
        }
    }

    /// Sets where the message from one place stands; nil takes its mark away.
    mutating func talk(_ workspace: String, project: String?, thread: String?, state: BotTalk.State?) {
        let at = bots.firstIndex { $0.workspace == workspace } ?? bots.endIndex
        if at == bots.endIndex { bots.append(WorkspaceBot(workspace: workspace)) }
        // A Thread wins over its Project.
        let talk = BotTalk(project: thread == nil ? project : nil, thread: thread, state: state?.rawValue ?? "")
        var talks = (bots[at].talks ?? []).filter { $0.project != talk.project || $0.thread != talk.thread }
        if state != nil { talks.append(talk) }
        bots[at].talks = talks
    }

    func state(_ workspace: String, project: String?, thread: String?) -> BotTalk.State? {
        let talks = bots.first { $0.workspace == workspace }?.talks ?? []
        return talks.first { $0.thread == thread && (thread != nil || $0.project == project) }?.known
    }

    mutating func entry(_ kind: String, _ text: String) -> ChatEntry {
        entries += 1
        return ChatEntry(id: "wb\(entries)", kind: kind, text: text)
    }

    /// The first words of the message, as a model would name the work.
    static func title(_ text: String) -> String {
        let line = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? text
        return line.count <= 48 ? line : String(line.prefix(47)) + "…"
    }
}
