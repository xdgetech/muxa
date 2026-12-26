# 0127: The Inbox first, Work second, Focus only to step in

## Status

Accepted by the developer (2026-12-26). Built the same day. Amends ADR 0070 and 0086 (navigation). Builds on ADR 0121 to 0126. ADR 0128 replaces §2: Work is now called Projects and shows every Workspace.

## Context

- The target is 70% Inbox, 25% Workspace Bot, 5% Focus.
- Focus is a main place beside the Inbox today. On a phone it is the Workspaces tab, a list of Tasks.
- The Workspace Bot is only a button that opens a sheet. New Task has the same weight.
- A started Task opens in Focus at once, so each start pulls the user into the terminal.
- No screen lists Threads. A Thread opens only from the menu of a Task or an item.

## Decision

1. **The main places are Inbox, Work and Bots**, with Settings as today. The app opens on the Inbox on every device.
2. **Work replaces Tasks and Workspaces.** It shows one Workspace at a time: the message field of its Workspace Bot on top, then its Threads by Project. Threads without a Project come last. A Thread's row says what it waits for: you, an agent, or nothing. Done Threads are one tap away.
3. **A Thread is a page in Work**, not only a sheet: its plan, Tasks, history, and a field that writes to the Bot about this Thread.
4. **Focus is not a main place.** A Task opens in Focus from its Thread, its Inbox item, Go to Task, or Next Needs you. Back returns to where the user was. The Mac keeps `⌘⇧F`, the Focus sidebar and the panes.
5. **Starting a Task stays where the user is.** The app shows a short notice with Open. New Task moves into the menu of the message button; `⌘⇧N` stays.
6. **Terminals without a Thread stay reachable**: the Other terminals group moves to the end of Work.
7. **The host counts what the target needs, and sends it nowhere.** Per closed Task: was it opened in Focus, and did the user or the Bot start it. Per Thread: how many times the user replied or decided. `muxa-cli stats` prints the last 30 days. It counts only from this version on.

## Consequences

- The user learns one new place. The Tasks tab's order by state goes; Needs you is in the Inbox and on each Thread's row.
- The wire gets one field, `opened`, on a Thread's Task, and one request, `stats`. The rest is in the clients.
- Android loses its Recent list with the Tasks tab. ADR 0106 stays on the Mac, in the Focus sidebar.
- `mode.focus` and the UI tests that open a Task from the Tasks tab change with it, on purpose.
- Alternatives not taken:
  - Keep the Tasks tab beside Work: four places, and two lists of the same work.
  - Merge Bots into Work: a Bot is a standing helper with its own Routines and memory, not a piece of work.
  - Remove Focus from the Mac: long terminal work on the desktop still needs it.
