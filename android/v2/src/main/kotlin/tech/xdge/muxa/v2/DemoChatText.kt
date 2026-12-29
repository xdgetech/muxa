package tech.xdge.muxa.v2

/** The Chat of [DemoContent.CHAT_TEXT], as MuxaV2's `chatText`. */
internal fun chatTextContent(): DemoContent {
    val standard = DemoContent.STANDARD
    val result = (1..12).joinToString("\n") { "test session::case_$it ... ok" }
    val reply = """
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
    """.trimIndent()
    val entries = listOf(
        ChatEntry("u1", "user", "Refresh the session before it expires.\n期限の 60 秒前に更新してください。"),
        ChatEntry("t:1", "tool", tool = ChatTool("Bash", "cargo test session", result)),
        ChatEntry("a1", "assistant", reply),
    )
    return standard.copy(chats = standard.chats + ("t1" to ChatUpdate(reset = true, entries = entries)))
}
