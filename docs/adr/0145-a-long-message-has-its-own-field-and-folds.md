# 0145: A long message has its own field on the Mac, and folds when shown

## Status

Proposed (2026-12-28). Extends ADR 0135.

## Context

- A pasted text of 100 lines stopped the Mac app for seconds to minutes, and each typed character stopped it again. The cause is SwiftUI's vertical `TextField` on macOS (`docs/findings/mac-text-input.md`).
- After sending, the whole text was laid out in the Thread's History, which shows 8 lines of it, and in the Bot's chat.

## Decision

1. **Every field for a message is a `MessageField`.** On the Mac it is a `TextEditor` that grows to the same number of lines as before and then scrolls. On iOS it stays a `TextField`.
2. **A field's height comes from the first lines only**, so it does not depend on the length of the text.
3. **History lays out the first 30 lines** of a longer text until the user picks Show More.
4. **The user's own message in a chat folds** above 40 lines or 4,000 characters: 20 lines and Show More. Copy Message and Select Text still give all of it.

## Alternatives

- **An `NSTextView` of our own:** exact heights, but focus, accessibility and drops would be ours to write.
- **Show the whole message in the chat:** 0.8 s without an answer each time it appears.

## Consequences

- Show More on a very long message takes as long as showing it took before.
- The field of a Task's Chat keeps its fixed height.
