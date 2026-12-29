# 0150: A message of a Chat is one text view, so its text selects and copies

## Status

Proposed (2026-12-30). Extends ADR 0145.

## Context

- MarkdownUI makes one SwiftUI `Text` for each paragraph, list item and table cell. On the Mac a drag from the first to the last line of a reply copied only its first paragraph. On iOS a `Text` copies only as a whole.
- On Android only the agent's replies could be selected. The user's messages and tool results could not.
- The ways around it, Select Text and Copy Message, were in a menu that nothing on the screen shows.
- A `Text` for each block is also slow in a long Chat (Consequences).

## Decision

1. **On Apple devices each message is one `NSTextView` or `UITextView`** with TextKit 1. A selection runs through paragraphs, lists, code and, on the Mac, tables.
2. **Foundation parses the Markdown** (`MessageBlock` in MuxaKit). The rest of the app keeps MarkdownUI.
3. **What is copied is not what is drawn.** A list item copies as `- ` or `1. `, cells with tabs between them, and blocks with one empty line between them. Bold and code have no `**` or backticks. Copy Message still gives the Markdown as the agent wrote it.
4. **A table on iOS stays in MarkdownUI**, between the text views: UIKit has no tables in text there. A cell copies as a whole.
5. **Each message has a copy button, and each code block its own.** On the Mac they show under the pointer. On a phone and a tablet they are always there, small.
6. **On iOS the menu of a row moved to the copy button** (hold it), because touch and hold on the text now selects.
7. **Android keeps its Markdown renderer** in a `SelectionContainer` for each message. The app removes the spaces the renderer puts around inline code, and copies bullets as `- `.
8. **Rows of the Mac's and iOS's Chat are compared by their entry**, so a reply that grows draws only its own row.

## Alternatives

- **Make Select Text easier to find:** it stays a second place to read the same text.
- **One text view for the whole Chat:** a selection could run over several messages, but the list, its folding and its place would be ours to write.
- **A web view, as in the Reader:** one for each message is slow, and one for the Chat has the same cost as above.

## Consequences

- A selection stops at the end of a message. Copy Chat takes all of them.
- Long lines of code wrap on Apple devices. They scrolled sideways before. A copy has no line breaks added.
- Times of `ChatCheck` in a debug build on one Mac, 450 entries with long replies, before and after:

| | Before | After |
|---|---|---|
| Open, longest stop | 0.49 s | 0.22 s |
| Scroll up, one step: mean, worst | 37 ms, 440 ms | 14 ms, 60 ms |
| Scroll down, one step: mean, worst | 13 ms, 88 ms | 4 ms, 13 ms |
| 60 updates of the last reply, longest stop | 0.45 s | 0.04 s |
