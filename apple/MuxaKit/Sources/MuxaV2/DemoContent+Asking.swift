import Foundation

extension DemoContent {
    /// The standard demo with agents waiting on questions (`-demo-asking`):
    /// docs-audit asks one question whose options wrap on a phone, after a long
    /// conversation, and Codex's fix-login asks one muxa cannot answer by key.
    public static let asking: DemoContent = {
        var content = DemoContent.standard
        var history: [ChatEntry] = [ChatEntry(id: "u0", kind: "user", text: "Audit the docs and fix what is out of date.")]
        for n in 1...12 {
            history.append(ChatEntry(
                id: "a\(n)", kind: "assistant",
                text: "Checked page \(n) of the guide. Its examples still match the current API, so it stays."))
        }
        history.append(ChatEntry(
            id: "a13", kind: "assistant",
            text: "Three pages moved. The README links each of them, and the old links now return 404."))
        history.append(ChatEntry(id: "t:q", kind: "tool", tool: ChatTool(name: "AskUserQuestion", summary: "How should I fix the README links?")))
        content.chats["t2"] = ChatUpdate(
            reset: true, entries: history,
            prompt: ChatPrompt(
                entry: "t:q", kind: "question",
                question: "How should I fix the README links to the three pages that moved to the new documentation site last week?",
                options: [
                    ChatOption(label: "Point each link at the page's new address on the documentation site", input: "1"),
                    ChatOption(label: "Remove the links and describe the pages in the README", input: "2"),
                    ChatOption(label: "Keep the old links and add redirects on the old site", input: "3"),
                ]))
        var codex = content.chats["t1"] ?? ChatUpdate(reset: true, entries: [])
        codex.entries.append(ChatEntry(
            id: "t:ask", kind: "tool", tool: ChatTool(name: "request_user_input", summary: "Which session store should the refresh use?")))
        codex.prompt = ChatPrompt(
            entry: "t:ask", kind: "question",
            question: "**Store**\n\nWhich session store should the refresh use?\n- Redis (Recommended): Shared by every server.\n- Memory: Lost on restart.\n\n**Timing**\n\nHow early should it refresh?\n- 60 s before expiry\n- 5 min before expiry",
            options: [])
        content.chats["t1"] = codex
        // As the host does for an agent that waits (ADR 0121).
        content.inbox.insert(
            InboxItem(id: "d0", kind: .decide, title: "docs-audit waits on you", note: nil, workspace: "app", due: nil,
                      created: 1_764_000_000, source: "task", terminal: "t2", routine: nil, waiting: true), at: 0)
        return content
    }()
}
