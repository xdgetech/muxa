# 0132: A Thread opens on its state and its outputs

## Status

Accepted by the developer (2026-12-27). Replaces ADR 0127 §3: the field of a Thread no longer writes only to the Bot. Builds ADR 0128 B for a Thread; the list on a Project's page is not built. ADR 0138 replaces where §4 reads from: the host now copies the files. §7 was added on 2026-12-29. ADR 0147 and 0148 change §6 and §7 on a wide Mac window.

## Context

- A Thread's page listed its Tasks and history. The user had to open the Task to learn what happened last, and to see what it made.
- The developer opens a Thread for three things: the last state, the outputs (QA images, design documents, HTML), and then to approve or change the direction.
- The field on the page always wrote to the Workspace Bot, which passed the text on. The user could not write to a Task without its terminal on screen.
- The files a review names were only on its Inbox item, and opened only while the agent's terminal was there.

## Decision

1. **The page has an order: what happened last, the outputs, then the rest** (plan, Tasks, history). The last state is the agent's own words: its report, question or failure, or its last reply while it works. muxa writes no summary.
2. **The way to decide stays at the bottom of the screen**, also over an open output: the main button (Approve, Approve Plan, Retry) and one field. What the field does follows the card: Request Changes on a review, a reply on a question or a failure, a message to the Bot on a plan. Without a card it writes to the Task's agent, and to the Bot when the Thread has no open Task. `To:` names who gets it. With several cards, the user picks one.
3. **The host keeps the files and links of each Task's last review on its Thread** (`outputs`). A new review of the Task replaces them. They stay when the Task closes.
4. **`thread-output` opens one of those files.** The path must be in the list. The host reads the working place, or the repo's default branch once the worktree is gone. It opens documents, images and tracked files only, so an ignored file with a secret stays closed, even when an agent names it.
5. **`task-message` gives a text to a Task's agent** without its terminal on screen. It is Request Changes without an item: it answers an open review, starts an ended or paused agent again, and is refused while the agent waits on a menu.
6. **Chat is one tap away**, in a column on a wide Mac window and in a sheet elsewhere. On a phone, Open Task and Mark Done are in the ⋯ menu.
7. **On the Mac an open output is almost as large as the window**, and keeps that size while the window changes, also in full screen. All Files and the changed files open at the same size. It stays a sheet: the sheet already closes on Esc, keeps the page behind it as it was, and blocks its keys, clicks and VoiceOver.

## Consequences

- An ignored file, such as a screenshot in `.muxa/`, goes with its worktree on Approve. The list then says it is no longer on the host. The host still copies nothing (ADR 0128 B3). ADR 0138 changes this.
- Outputs start with this version. An older Thread shows only All Files while its agent is there.
- A host before this ADR refuses `task-message`; the app shows the error and keeps the text.
- Alternatives not taken:
  - Chat as the main part of the page (the first proposal): it shows the work, but the user must read it to find the state and the files.
  - Copy each output to the state folder: it survives Approve, but muxa must then manage the space and old copies.
  - Labels such as "QA" or "design" on outputs: agents do not write them, and muxa would guess.
  - An overlay for an open output, as the Reader has in Focus: muxa must then block the page behind it itself. A separate window or tab: the user must find the way back to the Thread.
