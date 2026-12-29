import Foundation

extension DemoContent {
    /// The standard demo whose fix-login (t1) has a History of long reports
    /// (`-demo-history`): most entries fold, and one click does not
    /// show them all. Its Chat is as long.
    public static let longHistory: DemoContent = {
        var content = DemoContent.standard
        content.said["t1"] = (1...14).flatMap { n in
            [
                ThreadEntry(at: 0, kind: "reply", text: request(n)),
                ThreadEntry(at: 0, kind: "review", text: report(n)),
            ]
        }
        content.chats["t1"] = ChatUpdate(reset: true, entries: (1...30).flatMap { n in
            [
                ChatEntry(id: "u\(n)", kind: "user", text: request(n)),
                ChatEntry(id: "t:\(n)", kind: "tool",
                          tool: ChatTool(name: "Edit", summary: "src/auth/step\(n).ts", result: "Updated.")),
                ChatEntry(id: "a\(n)", kind: "assistant", text: report(n)),
            ]
        })
        return content
    }()

    private static func request(_ n: Int) -> String {
        let steps = (1...(n % 7 + 2)).map {
            "\($0). Check step \($0) of `src/auth/step\($0).ts` and say what the server sends back when the session ends early."
        }
        return "Round \(n) of the login work.\n\n" + steps.joined(separator: "\n") + "\n\n**Keep to these rules**\n- Do not push.\n- Run every test again."
    }

    private static func report(_ n: Int) -> String {
        let points = (1...(n % 7 * 2 + 1)).map {
            "- **Point \($0)**: the refresh of `session.ts` starts before the token ends, and a slow network no longer signs the user out.\n  - It is checked in `login.test.ts`."
        }
        return """
            Round \(n) is done (`a1b2c3\(n)`), and nothing is pushed.

            ## What changed

            \(points.joined(separator: "\n"))

            ### Tests

            | Suite | Run | Failed | Note |
            |---|---|---|---|
            | Login | \(n * 12) | 0 | with a slow network |
            | Session | 30 | 1 | fails on `main` too, for the same reason |

            ```sh
            make check
            make test-login SERVER=http://127.0.0.1:8080 RETRIES=\(n)
            ```

            > The old timer stays until the next release.

            1. Is the margin of 60 seconds right?
            2. Can the old timer go?
            """
    }
}
