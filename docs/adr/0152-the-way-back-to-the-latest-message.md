# 0152: Chat has a button to the latest message, in a row of its own

## Status

Proposed (2027-01-02). Extends ADR 0016.

## Context

- A long Chat had no quick way back to its end.
- On Android a long Chat could open at its first message. The app's own scroll counted as the user's, so it stopped following.

## Decision

1. **The button shows only while the user reads further up.** It goes to the end, and the Chat follows new messages again.
2. **It has a row of its own** between the messages and the prompt card. It covers no text.
3. **A new message never moves what the user reads.** The button then says "New messages".
4. **The scroll repeats until the end is on the screen.** A row gets its height only when it shows.
5. **On the Mac the key is `⌃⌘↓`**, in the Go menu and in Settings › Keyboard. `⌘↓` belongs to the message field. An iPad's keyboard has the same key.

## Alternatives

- **A button that floats over the messages**, as most apps have: it covers the text that the user reads.

## Consequences

- The list gets shorter by the height of the row while the button shows.
