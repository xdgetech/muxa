# 0122: The user replies to a Task and reads its files in the Inbox item

## Status

Accepted by the developer (2026-12-26), built. Changes ADR 0072 (Request changes) and adds to ADR 0120. Wire: `protocol/PROTOCOL-v2.md`, Task actions and `Item`.

## Context

- Request changes worked only on a Review item whose agent was still running. After the agent ended or the Task was paused, the user had to open Focus.
- A Failed item had Retry, but no way to say what to do differently.
- The item said what changed only in words. The diff, documents and images were in the Reader, inside Focus.

## Decision

1. **Every item that a Task made takes a reply.** The request stays `inbox-request-changes`; only what it accepts grows. The apps call it Request Changes on a Review item and Reply on the others.
2. **A reply starts an agent that ended or was paused.** The reply is added at the end of `.muxa/TASK.md`, and the agent's start message tells it to do what the last reply says. The Task's other items then point to the new agent.
3. **A reply is refused while the agent is at a menu** (`conflict`). The text and its Return would pick a choice the user did not see (ADR 0009). Such an agent has its own item with the choices (ADR 0121).
4. **An item carries `files`**, the paths from `.muxa/review.json`, instead of a list in the note.
5. **The item shows the Task's files.** The files the agent named come first, then the other changes. Outside a repo, the documents and images follow. A file opens in the Reader over the Inbox. The apps use the Reader's lists, so a path the host did not list never opens (invariant 3).
6. **A choice made in the Inbox is sent at the terminal's own size.** The app attaches, sends the input and detaches. The agent's screen does not change its size.

## Consequences

- The user can review, ask for changes and answer without Focus.
- `.muxa/TASK.md` grows by one section per reply to an ended agent.
- An older app shows neither the files nor Reply on the other kinds.
- An agent program that takes no start message cannot start with a reply; the host answers `bad-request`.
- Alternatives not taken:
  - A new `inbox-reply` request: two requests would do the same thing, and older apps would lack the restart.
  - Type the reply after the new agent has started: nothing says when its input is ready.
