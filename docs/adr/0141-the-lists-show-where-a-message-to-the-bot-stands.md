# 0141: The lists show where a message to the Bot stands

## Status

Proposed (2026-12-28). Extends ADR 0124, 0128 and 0132.

## Context

- A Workspace has one Bot and one conversation for all its Projects (ADR 0124, 0128). A Project's row showed only the state of its Threads. While the Bot worked on a message from a Project without Threads, nothing showed.
- Only the host sees every device's messages, their places and their order.
- A Thread that waited for the user hid that another of its Tasks still worked.
- The Chat of a Project showed the Bot's last three actions of the whole Workspace, so another Project's Tasks were at its top.

## Decision

1. **The host says where the messages from each place stand** (`talks` of `WorkspaceBot`): `queued`, `working`, `waiting` or `unread`. A place is the Thread the user picked, else the Project they wrote in, else the Workspace without a Project.
2. **The host matches messages to the turns the agent reports.** Messages sent while the Bot works wait for a later turn, or belong to this one when the agent becomes idle and starts no other. Claude Code and Codex go through the same rule. No text is read.
3. **What the host does not know has no mark.** Talks are in memory, as `opened` (ADR 0106). After a restart nothing is marked until the next message. It never guesses a Project.
4. **An answer is read once for all devices** (`workspace-read`), when it is on screen in a window the user looks at: on the page it was written in, or in the Bot's conversation opened for that place. The same conversation opened from another Project does not count.
5. **A Project's row shows its own mark, and a Thread's row the Thread's.** A closed Project on the Mac also stands for its Threads and shows the most urgent mark. Without a Project, the mark is on "Without a Project", which is then listed.
6. **A Thread that waits keeps its reason and adds "1 Task working".**
7. **A page shows the last three actions of its own place**, filtered first. An action belongs to the Project its Thread is in now, so it moves with the Thread. A refused action without a Thread has the Project the user wrote in. One whose place is not known shows only in the whole Workspace's conversation, which shows all. So does the only page of a Workspace without Projects. With a Thread picked there, only the Thread's show.

## Consequences

- An older host sends no `talks`: the apps show no mark and never send `workspace-read`. An older app ignores the new fields.
- The conversation is still one for the Workspace. ADR 0128 part C would change that.
- Typed text in the Bot's terminal is not a message (ADR 0124), so it has no mark.
- Alternatives not taken:
  - The app remembers what it sent. Another device would show nothing, and a restart of the app would lose it.
  - The Bot names the Project it answers. It can be wrong or forget it, and a mark must not depend on the model.
  - Keep talks in a file. After a restart the host cannot tell whether a turn ended meanwhile.
