# 0148: An open output is beside Chat

## Status

Accepted by the developer in its aim (2026-12-29); the layout is proposed. Replaces ADR 0132 §7 where the window has room for Chat. Extends ADR 0147. Mac only.

## Context

- An open output was a sheet almost as large as the window. It covered Chat, so the user could not look at an image or a document and talk with its agent about it.
- The list of Projects, the page, the output and Chat do not all fit side by side at a width to read.

## Decision

1. **An open output takes the place of the Thread's page, and Chat stays beside it**, with the same edge to drag. All Files and the changed files open there too.
2. **The page stays under it.** Done or Esc shows it again where it was. Esc and the arrow keys stay with a text being written.
3. **A button gives the output the room of Chat**, and shows Chat again. It also opens a Chat that was closed.
4. **When the agent makes the open file again, the new one shows**, so the user sees the change they asked for in Chat.
5. **A window without room for Chat keeps the sheet.** The open file stays open when the window changes between the two.

## Alternatives

- **Three columns, page, output and Chat:** each has about 370 points on a 1440 point window.
- **Panes the user splits freely:** it needs its own keys, focus and saved layouts. It can follow.
- **Chat inside the sheet:** it covers the list of Projects, and Chat moves each time a file opens.

## Consequences

- An output is smaller than before while Chat is open, and never covers the list of Projects.
