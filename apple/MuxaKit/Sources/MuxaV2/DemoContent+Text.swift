extension DemoContent {
    /// The standard demo whose fix-login (t1) has a Chat with every kind of
    /// text (`-demo-text`): paragraphs, lists, code, a table and Japanese.
    public static let chatText: DemoContent = {
        var content = DemoContent.standard
        content.chats["t1"] = ChatUpdate(reset: true, entries: [
            ChatEntry(id: "u1", kind: "user", text: "Refresh the session before it expires.\n期限の 60 秒前に更新してください。"),
            ChatEntry(id: "t:1", kind: "tool", tool: ChatTool(
                name: "Bash", summary: "cargo test session", result: (1...12).map { "test session::case_\($0) ... ok" }.joined(separator: "\n"))),
            ChatEntry(id: "a1", kind: "assistant", text: """
                The session now refreshes **60 s** early in `session.ts`.

                更新に失敗したときは、一度だけやり直します。

                - Keeps the old token until the new one works
                - Signs out only when the server says so
                  - 理由は画面に出ます

                ```ts
                function refresh(token: Token) {
                    // 期限の前に更新する
                    return renew(token);
                }
                ```

                | Suite | Run | Failed |
                |---|--:|--:|
                | Login | 12 | 0 |
                | 更新 | 30 | 1 |

                Shall I open a pull request?
                """),
        ])
        return content
    }()
}
