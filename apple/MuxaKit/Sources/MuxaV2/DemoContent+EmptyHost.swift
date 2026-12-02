import Foundation

extension DemoContent {
    /// A host just set up (ADR 0109): no Workspace, Task or Inbox item, and
    /// Claude Code not logged in. The UI tests walk Get started on it.
    public static let emptyHost: DemoContent = {
        var content = DemoContent(terminals: [], screens: [:], inbox: [], routines: [], workspaces: [])
        content.hostCheck = DemoHost.emptyCheck
        return content
    }()
}
