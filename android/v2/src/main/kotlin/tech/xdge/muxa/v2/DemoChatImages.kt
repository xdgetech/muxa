package tech.xdge.muxa.v2

import kotlin.time.Duration.Companion.milliseconds

/** How many lines the slow reply of [DemoContent.CHAT_IMAGES] has. */
internal const val SLOW_LINES = 30

private const val MADE = "/home/demo/.codex/generated_images/01a00000-0000-7000-8000-000000000001/exec-1.png"

/** The Chat of [DemoContent.CHAT_IMAGES], as MuxaV2's `chatWithImages`. */
internal fun chatImagesContent(): DemoContent {
    val standard = DemoContent.STANDARD
    val earlier = (1..24).flatMap { n ->
        listOf(
            ChatEntry("u$n", "user", "Check page $n of the sign-in flow."),
            ChatEntry(
                "a$n", "assistant",
                """
                    Page $n is fine. The fields keep their text when the user goes back.

                    - The button is off until both fields have text
                    - An error shows under its own field
                """.trimIndent(),
            ),
        )
    }
    val made = ChatTool("exec", "image_gen: a harbour at night", "Script completed", images = listOf(ChatImage(MADE, made = true)))
    val seen = ChatTool("exec", "view_image Output/phone.png", "Script completed", images = listOf(ChatImage("Output/phone.png"), ChatImage()))
    val entries = earlier + listOf(
        ChatEntry("ask", "user", "Show me two layouts for the sign-in page, and a picture for its start."),
        ChatEntry("t:made", "tool", tool = made),
        ChatEntry("t:seen", "tool", tool = seen),
        ChatEntry(
            "both", "assistant",
            """
                Here are both layouts. **A** keeps the form in the middle, **B** has a side column.

                ![Layout A and B side by side](./Output/board.png)

                On a phone both become one column:

                - Layout A on a phone ![Layout A on a phone](Output/phone.png)
                - Layout B is the same there
            """.trimIndent(),
        ),
        ChatEntry(
            "gone", "assistant",
            """
                The first draft is no longer here:

                ![The first draft](Output/draft.png)

                ![A logo on the web](https://example.com/logo.png)

                Which layout do you want?
            """.trimIndent(),
        ),
    )
    return standard.copy(
        chats = standard.chats + ("t1" to ChatUpdate(reset = true, entries = entries)),
        chatImages = mapOf("Output/board.png" to BOARD, "Output/phone.png" to PHONE, MADE to DRAWING),
        writesSlowly = 500.milliseconds,
    )
}

// Made-up pictures: two page layouts, a phone and a house at the sea.
private const val BOARD =
    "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" +
        "AABJRU5ErkJggg=="
private const val PHONE =
    "iVBORw0KGgoAAAANSUhEUgAAAYYAAANMBAMAAACqQhctAAAAFVBMVEXz9vgvb97///8iMDzm6/D/8cx6WwD8J9wCAAACo0lEQVR42u3a0W2DQBBFUYTkAnAF" +
        "eJUKkg4iCvAPLaT/EvIfWeA4djRvOaeDqwEJdmeY8g0aNGjQoEGDBg0aNGjQoEGDBg0aNGjQoEGDBg0aNGjQoEGDBg0aNGjQoEFDTw3tKTRo0KBBgwYNGjRo" +
        "0KBBg39RDRo0aNCgQYMGDRo0aNCgQYMGDRo0bDUAAAAAAAAAAAAAcNvYqpv3ElqC9CnsT6K1+EGMIQ1z/hi2BjHGNMwaije0lv9CaNCgQYMGDRo0aNCgQYOG" +
        "3IaPV3jXoEGDBg0aNGjQoEGDBg3+RTVo0KBBgwYNGjRo0KBBgwYNGjTUbFhqeaRhWSpH3NXwVq7h85ANy1L6YdKgQYMGDRo0aNCgQYMGDRo0aNCgQYPz1piG" +
        "Hs7uu7hDcR+nQYMGDRo0aNBgbybg29t/XI0G5xoaNGjQoEGDBg0aNGjQoEGDBg0aNOQ3OG+t0WBv5tUJ7uM0aNCgQYMGDRo0aNCgQYMGDRo0aDhOw2Wq5PxI" +
        "Q62EnxH3NUzV/L7hUq7hfMiGaSr9MGnQoEGDBg0a/v6NfMNFgwYNGjRo0OBbQ4MGDRo0aOi2wf1DjYYe7rK6uFPs4W7XnoAGDRo0aNCgQYMGDRo0aNCgQYMG" +
        "DRo0aNCgQYOGQg1jTMKsoXjDkP865AxiYwwxg9hKCBnE5hhCBjHsGNOnAAAAAAAAfTmt9V3zE3YiMhK2I9YUfTecYhquXTesa/7DpEGDBg0aNGjQoEFDVsPX" +
        "v9KgQYMGDRo0aMhr8N2qQYMGDRo0aNCgQcMrG+xr1Giwv1SkoYdduB52ErvYDQUAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA" +
        "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAHi6b0RMEszFGLbUAAAAAElFTkSuQmCC"
private const val DRAWING =
    "iVBORw0KGgoAAAANSUhEUgAAA8AAAAKABAMAAACh1wxwAAAAFVBMVEUVMkr/0noLHzDp7vLJVT1rSjI+bpI2gsY1AAAE0UlEQVR42u3c0UnEUBCG0YhbgGnB" +
        "CoRYwIK2YAv2X4IPPgmyInuTO/PnfBWEOcxkg+CySJIkSZIkSZIkSZIkSZIkSZIkSZIkSZIkSZIkSZIkSZIkSZIkSZIkSZIkSZIkSZIkSTpl63cGkazLOLOH" +
        "9WdPRpK7vpY4fX0t8Rl8Caf7Ek73JZz6+8ovrbP4Eo4+0I50vi/h7APtSMcvsBVOX2ArHL7AVjh9ga1w+AJb4fQFtsLhC2yF0xfYCocvsBUGrNYX2o0OX2Ar" +
        "DFitL7QbHb7AVhiwWl9oNxqwOl9oNxqwWl9oNxqwAKvsK9hLGLAAq+4r2EsYsACr7CvYSxiwAAuwAAuwryTfSYABAxZgARZgARZgwIABC7AAC7AA6/f8uRAw" +
        "YMACLMACrGO+k4wNsACr6kvYKxiwAKvsS9jQAAuwqr6EvYIBq/ONNjLAanyjXWjA6nyjDSx7hS0wYHW+0caVvcIWGLA632jDyl5hCxy+wkaVvcIWOHyFDSp7" +
        "hS1w+AobU/YKW+DwFTak7BW2wNnCfMOPtAFlCxtP9pF2oLOF+WYL880W5pv9S8tQopfY+mYvsXEkGxuEJEmSJEmSJEmSJEmSJEmSJEmSJEmSJEmSJEmSJEmS" +
        "JEmSJEmSJEmSJEmSJEmSJEmS9O/ey8Uk25fwyC4Vga9cAKvvhXajAQuwAAMGDBgwYMCAAQMWYAEGDBgwYMCAAQMGLMACDBgwYMCAAQMGDBgwYAEWYMCAAQMG" +
        "DBgwYMACLMCAAQMGDBgwYMCABViABRgwYMCAAQMGDBiwAAswYMCAAQMGDBjw3l0q+l65DOu1IvAbl2FtFYE3LuOACwpvgEcCV4wLYAEWYMCAAQMGDBgwYMAC" +
        "LMCAAQMGDBgwYMCABViAAQMGDBgwYMCAAQMGLMDaHXj9O8CABViAAQM+HfDHzQADBgwYMGABFmDAgAEDBgwYMGDAgAELsAADBgwYMGDAgAEDFmABBgwYMGDA" +
        "gAEDBizAAgwYMGDAgAEDBgwYMGABFmDAgAEDBgwYMGDAAizAgAEDBgx4RFwAC7AAAwYMGDBgwIABAxZgAQYMGDBgwIABAwYswAIMGDBgwIABAwYMGDBgARZg" +
        "wIABAwYMGDBgwAIswIABAwYMGDBgwIA1oseKwC9cAOvOGz0TmApg3XujJwK70EcIzwPme4jwNGC+y/Ks6AADFmABFmABFmABBizAAizAAizAAgxYgAVYgAVY" +
        "gAVYgAELsAALsAALsAADFmABFmABFmABBizAAizAAizAAizAgAVYgAVYRwN/3mzuA3s2wJ4NMGBDBGyIgAHXBJbvYAEWYAEWYAEGLMACLMACLMACLMCABViA" +
        "BViABViAAQuwAAuwAAuwAAMWYAEWYAFWVWD/WqHmswEGbIiAAQMGDBhwZWD5DhZgARZgAQYswAIswAIswAIMWIAFWIAFWIAFWIABC7AAC7AAC7AAAxZgARZg" +
        "ARZgVQX2bx/2fzbAgA0RMGDAgAEDTgOW72ABFmDAAizAAizAAizAAgxYgAVYgAVYgAUYsAALsAALsAALMGABFmABFmABFmABBizAAizAAizAAgxYgAVYgAVY" +
        "gAVYgAELsAALsAALsAADFmABFmABFmABBizAAizAAizAAizAgAVYgDWxLwvPCZJgMiBeAAAAAElFTkSuQmCC"
