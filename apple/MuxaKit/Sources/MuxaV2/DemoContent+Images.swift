extension DemoContent {
    /// How many lines the slow reply of `chatImages` has.
    static let slowLines = 30
    private static let made = "/home/demo/.codex/generated_images/01a00000-0000-7000-8000-000000000001/exec-1.png"

    /// The standard demo whose fix-login (t1) has a long Chat with images
    /// (`-demo-images`): in replies, generated, only opened, and gone. Its agent
    /// answers a message line by line.
    public static let chatWithImages: DemoContent = {
        var content = DemoContent.standard
        content.chatImages = ["Output/board.png": board, "Output/phone.png": phone, made: drawing]
        content.writesSlowly = .milliseconds(500)
        let earlier = (1...24).flatMap { n in
            [ChatEntry(id: "u\(n)", kind: "user", text: "Check page \(n) of the sign-in flow."),
             ChatEntry(id: "a\(n)", kind: "assistant", text: """
                Page \(n) is fine. The fields keep their text when the user goes back.

                - The button is off until both fields have text
                - An error shows under its own field
                """)]
        }
        content.chats["t1"] = ChatUpdate(reset: true, entries: earlier + [
            ChatEntry(id: "ask", kind: "user", text: "Show me two layouts for the sign-in page, and a picture for its start."),
            ChatEntry(id: "t:made", kind: "tool", tool: ChatTool(
                name: "exec", summary: "image_gen: a harbour at night", result: "Script completed", images: [ChatImage(path: made, made: true)])),
            ChatEntry(id: "t:seen", kind: "tool", tool: ChatTool(
                name: "exec", summary: "view_image Output/phone.png", result: "Script completed",
                images: [ChatImage(path: "Output/phone.png"), ChatImage()])),
            ChatEntry(id: "both", kind: "assistant", text: """
                Here are both layouts. **A** keeps the form in the middle, **B** has a side column.

                ![Layout A and B side by side](./Output/board.png)

                On a phone both become one column:

                - Layout A on a phone ![Layout A on a phone](Output/phone.png)
                - Layout B is the same there
                """),
            ChatEntry(id: "gone", kind: "assistant", text: """
                The first draft is no longer here:

                ![The first draft](Output/draft.png)

                ![A logo on the web](https://example.com/logo.png)

                Which layout do you want?
                """),
        ])
        return content
    }()

    /// Made-up pictures: two page layouts, a phone and a house at the sea.
    private static let board = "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"
    private static let phone = "iVBORw0KGgoAAAANSUhEUgAAAYYAAANMBAMAAACqQhctAAAAFVBMVEXz9vgvb97///8iMDzm6/D/8cx6WwD8J9wCAAACo0lEQVR42u3a0W2DQBBFUYTkAnAFeJUKkg4iCvAPLaT/EvIfWeA4djRvOaeDqwEJdmeY8g0aNGjQoEGDBg0aNGjQoEGDBg0aNGjQoEGDBg0aNGjQoEGDBg0aNGjQoEFDTw3tKTRo0KBBgwYNGjRo0KBBg39RDRo0aNCgQYMGDRo0aNCgQYMGDRo0bDUAAAAAAAAAAAAAcNvYqpv3ElqC9CnsT6K1+EGMIQ1z/hi2BjHGNMwaije0lv9CaNCgQYMGDRo0aNCgQYOG3IaPV3jXoEGDBg0aNGjQoEGDBg3+RTVo0KBBgwYNGjRo0KBBgwYNGjTUbFhqeaRhWSpH3NXwVq7h85ANy1L6YdKgQYMGDRo0aNCgQYMGDRo0aNCgQYPz1piGHs7uu7hDcR+nQYMGDRo0aNBgbybg29t/XI0G5xoaNGjQoEGDBg0aNGjQoEGDBg0aNOQ3OG+t0WBv5tUJ7uM0aNCgQYMGDRo0aNCgQYMGDRo0aDhOw2Wq5PxIQ62EnxH3NUzV/L7hUq7hfMiGaSr9MGnQoEGDBg0a/v6NfMNFgwYNGjRo0OBbQ4MGDRo0aOi2wf1DjYYe7rK6uFPs4W7XnoAGDRo0aNCgQYMGDRo0aNCgQYMGDRo0aNCgQYOGQg1jTMKsoXjDkP865AxiYwwxg9hKCBnE5hhCBjHsGNOnAAAAAAAAfTmt9V3zE3YiMhK2I9YUfTecYhquXTesa/7DpEGDBg0aNGjQoEFDVsPXv9KgQYMGDRo0aMhr8N2qQYMGDRo0aNCgQcMrG+xr1Giwv1SkoYdduB52ErvYDQUAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAHi6b0RMEszFGLbUAAAAAElFTkSuQmCC"
    private static let drawing = "iVBORw0KGgoAAAANSUhEUgAAA8AAAAKABAMAAACh1wxwAAAAFVBMVEUVMkr/0noLHzDp7vLJVT1rSjI+bpI2gsY1AAAE0UlEQVR42u3c0UnEUBCG0YhbgGnBCoRYwIK2YAv2X4IPPgmyInuTO/PnfBWEOcxkg+CySJIkSZIkSZIkSZIkSZIkSZIkSZIkSZIkSZIkSZIkSZIkSZIkSZIkSZIkSZIkSZIkSTpl63cGkazLOLOH9WdPRpK7vpY4fX0t8Rl8Caf7Ek73JZz6+8ovrbP4Eo4+0I50vi/h7APtSMcvsBVOX2ArHL7AVjh9ga1w+AJb4fQFtsLhC2yF0xfYCocvsBUGrNYX2o0OX2ArDFitL7QbHb7AVhiwWl9oNxqwOl9oNxqwWl9oNxqwAKvsK9hLGLAAq+4r2EsYsACr7CvYSxiwAAuwAAuwryTfSYABAxZgARZgARZgwIABC7AAC7AA6/f8uRAwYMACLMACrGO+k4wNsACr6kvYKxiwAKvsS9jQAAuwqr6EvYIBq/ONNjLAanyjXWjA6nyjDSx7hS0wYHW+0caVvcIWGLA632jDyl5hCxy+wkaVvcIWOHyFDSp7hS1w+AobU/YKW+DwFTak7BW2wNnCfMOPtAFlCxtP9pF2oLOF+WYL880W5pv9S8tQopfY+mYvsXEkGxuEJEmSJEmSJEmSJEmSJEmSJEmSJEmSJEmSJEmSJEmSJEmSJEmSJEmSJEmSJEmSJEmS9O/ey8Uk25fwyC4Vga9cAKvvhXajAQuwAAMGDBgwYMCAAQMWYAEGDBgwYMCAAQMGLMACDBgwYMCAAQMGDBgwYAEWYMCAAQMGDBgwYMACLMCAAQMGDBgwYMCABViABRgwYMCAAQMGDBiwAAswYMCAAQMGDBjw3l0q+l65DOu1IvAbl2FtFYE3LuOACwpvgEcCV4wLYAEWYMCAAQMGDBgwYMACLMCAAQMGDBgwYMCABViAAQMGDBgwYMCAAQMGLMDaHXj9O8CABViAAQM+HfDHzQADBgwYMGABFmDAgAEDBgwYMGDAgAELsAADBgwYMGDAgAEDFmABBgwYMGDAgAEDBizAAgwYMGDAgAEDBgwYMGABFmDAgAEDBgwYMGDAAizAgAEDBgx4RFwAC7AAAwYMGDBgwIABAxZgAQYMGDBgwIABAwYswAIMGDBgwIABAwYMGDBgARZgwIABAwYMGDBgwAIswIABAwYMGDBgwIA1oseKwC9cAOvOGz0TmApg3XujJwK70EcIzwPme4jwNGC+y/Ks6AADFmABFmABFmABBizAAizAAizAAgxYgAVYgAVYgAVYgAELsAALsAALsAADFmABFmABFmABBizAAizAAizAAizAgAVYgAVYRwN/3mzuA3s2wJ4NMGBDBGyIgAHXBJbvYAEWYAEWYAEGLMACLMACLMACLMCABViABViABViAAQuwAAuwAAuwAAMWYAEWYAFWVWD/WqHmswEGbIiAAQMGDBhwZWD5DhZgARZgAQYswAIswAIswAIMWIAFWIAFWIAFWIABC7AAC7AAC7AAAxZgARZgARZgVQX2bx/2fzbAgA0RMGDAgAEDTgOW72ABFmDAAizAAizAAizAAgxYgAVYgAVYgAUYsAALsAALsAALMGABFmABFmABFmABBizAAizAAizAAgxYgAVYgAVYgAVYgAELsAALsAALsAADFmABFmABFmABBizAAizAAizAAizAgAVYgDWxLwvPCZJgMiBeAAAAAElFTkSuQmCC"
}
