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
