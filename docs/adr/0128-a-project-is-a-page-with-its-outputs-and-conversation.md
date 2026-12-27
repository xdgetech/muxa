# 0128: A Project is a page, with its outputs and its own conversation

## Status

Accepted by the developer as recommended (2026-12-27). Adds to ADR 0124, 0126 and 0127.

- **A and D: built the same day.** D replaces the "one Workspace at a time" of ADR 0127 §2. Not checked with a real agent yet.
- **B: next, not built.** The page has Threads and Chat until then. ADR 0138 replaces B3: the host copies the files.
- **E: built on 2026-12-27, proposed.** The Mac's Projects are a tree.
- **C: last, not built,** and only after its condition below is met. It will replace ADR 0126 §6.

## Context

- Before this ADR a Project was a heading in Work (ADR 0127). It could not be opened, and a Project without an open Thread did not show.
- A Workspace has one conversation (ADR 0124). It is about every Project, and the Bot can still remember one client while it works for another (ADR 0126 §6).
- Work showed one Workspace at a time, and the user picked it. The developer finds this a burden (2026-12-26).
- A Thread's log keeps the text of a review, not its files and links. Those are on the Inbox item, and the Inbox keeps the last 100 Done items.
- After Approve the files mostly still exist: a Task's folder stays (ADR 0068 §7), and a merged branch is in the repo. But the Reader opens files by terminal, and the terminal is gone.
- The new version of Claude Projects (beta, read on 2026-12-26 in its [docs](https://code.claude.com/docs/en/claude-projects) and [help page](https://support.claude.com/en/articles/9517075-what-are-projects)) has the same base as muxa:

| | Claude Projects (beta) | muxa before this ADR |
|---|---|---|
| Coordinator | one conversation per Project | one per Workspace |
| Pieces of work | threads, grouped by what they wait for | Threads, with similar states |
| Memory | per Project, plus instructions | per Workspace and per Project |
| Outputs | a Context tab with added files and files from threads | none |
| Level above | not stated | Workspace, with its own logins and root |
| Work without a Project | stays outside Projects | a Thread with no Project |

## Decision

### A. A Project opens as a page (built)

1. **The Work tab is called Projects** (agreed by the developer, 2026-12-26). "Work" and "Workspace" are easy to confuse, and the tab opens on Projects. Threads without one come last, under "Without a Project". While a Workspace has no Projects, that entry has the name of the Workspace.
2. The tab lists the Projects, also those without open Threads, and each opens its page. A Thread that waits for the user stays in the tab's list and says why it waits, so it needs no extra tap.
3. The page shows the description and repos, with a link to Settings, and three parts: **Threads** (the open ones, then the done ones), **Chat**, and **Outputs** when B is accepted. The message field stays below all three.
4. **The answer shows where the user wrote.** Above the message field the page shows the last message sent from it and the Bot's answer. A tap opens Chat.
5. Chat is the conversation of the Workspace Bot until C, so it also has the messages about other Projects, and says so. With C it is the Project's own conversation.
6. `workspace-message` gets an optional `project`. Without C, the message goes to the Workspace Bot, and the host refuses a new Thread in another Project, as it does for a picked `thread`.

### B. A Project collects its outputs (accepted, next)

1. **An output belongs to its Thread.** The host records the `files` and `links` of each `.muxa/review.json` on the Thread, with the Task and the time. A newer review of the same Task replaces its list.
2. The Project's page shows the outputs of its Threads, the newest first. The list follows a Thread that moves. A Thread without a Project shows its outputs on its own page.
3. **The host copies nothing.** A new request opens an output by Thread and entry, never by a path from the client (invariant 3). The host reads it from the Task's place, or from the repo's default base after the worktree is gone. A file that is in neither shows as "no longer on the host".
4. The list starts with this version. Older reviews have only their text.

### C. A Project has its own conversation (accepted, last)

1. The Workspace's conversation stays, for work without a Project and for a user who does not want to choose. Each Project gets a second, optional one, which starts with its first message.
2. **One conversation owns a Thread:** its Project's, or the Workspace's when it has none. Only the owner acts on the Thread and is woken for its plan. A Thread whose plan is active cannot move.
3. **The Workspace Bot can pass a message on** with a new action, `pass`, that names a Project. The host gives the user's own text to that conversation, where it counts as the user's message. The Workspace's chat shows a link to it.
4. A Project's Bot is told its own Threads and gets the memory of the Workspace and its Project, as its Tasks do. The Workspace Bot no longer gets a Project's memory.
5. The limit of 3 running Tasks stays per Workspace, for all its conversations together.
6. A Project's Bot has its own label, not `@workspace`. Today's apps take the first `@workspace` agent of a Workspace, so a second one would show them the wrong chat.

**Condition for C:** first check ADR 0124 to 0126 with a real agent on a real host. `docs/plan.md` says this has not been done. C multiplies the part that is not proven.

### D. The user does not pick a Workspace (built)

1. **The Projects tab shows the Projects and Threads of every Workspace.** A Workspace is only a small label, and only when there is more than one. A Workspace still keeps its own logins, root and agents.
2. A message written in a Project or a Thread goes there. Nothing has to be found.
3. **For any other message, a short filing run picks the Workspace and the Project.** It is built like the Capture assistant (ADR 0084): no Workspace, no connections, no MCP servers. It reads the message, the names of the Workspaces and their repos, and the names and descriptions of the Projects, nothing else. It uses the command and logins of the assistant, also when the assistant is off, and ends after 90 seconds. There is no run when the host has one Workspace, or when the text has `#name`, as in Capture.
4. **When it is sure, the host sends the message on, and the app says where it went, with a link to that Chat.** When it is not, the app shows up to 3 places, and one tap sends the message. The user can also pick any other place, or remove the message.
5. **With several hosts, the message field names the host that finds the place,** and keeps the last one used. A host does not know the Projects of another. With one host there is nothing to pick.
6. A host before this ADR cannot find a place. With one Workspace the app sends the message to its Bot. With more, the user writes in a Project.
7. With C, the filing run also picks the conversation, so `pass` (C3) is not needed.

### E. The Mac shows the Projects as a tree (built, proposed)

1. **On the Mac the left column is a tree: the Projects, and under each its open Threads.** The developer found the cards too heavy there (2026-12-27). The page on the right already shows the description and the repos, so a row has only a name, the Workspace's label and a count. The iPhone and the iPad keep the cards.
2. The tree lists every open Thread, not only the waiting ones, because a row takes one line. This changes A2 on the Mac. A Thread that waits for the user is on the amber ground with its reason, and comes first in its Project.
3. **The mark opens and closes a Project, and its name picks it.** Closing changes nothing on the right. A closed Project says how many of its Threads need the user, and stands for its picked Thread. A Project without an open Thread has no mark.
4. Projects start open. The Mac remembers the closed ones, per host and Workspace, and sends them nowhere.
5. `↑` `↓` pick a row, `→` opens a Project or goes into it, `←` closes it or goes to a Thread's Project. "Ask the Bot" puts the keyboard in the message field, also from another place.
6. The rows look and fold as in the Focus sidebar and share its parts. The column is 340 points wide, not 280, so the message field below keeps its text on one line.

## Consequences

- A and B do not depend on C, and nothing in them is thrown away when C comes: `project` on `workspace-message` then picks the conversation.
- A is mostly client work on iOS, the Mac and Android, with one field on the wire. Until C, a Project's Chat mixes Projects. A Thread that does not wait for the user is one tap further away than today.
- B adds a field to the Thread's record and one request. An output can disappear when the user removes a Task's folder.
- C touches the Bot's turns, wakes, memory folder, labels and the chat of all three apps. Each conversation in use is one more agent process with its own token use. A message that is passed on costs a second turn.
- D costs one short agent run, so such a message starts some seconds later. A wrong pick gives the text to another Workspace's Bot, which cannot be undone. A user with strictly separate clients can write inside the Project.
- C still separates only what muxa loads. Work that must be kept apart belongs in two Workspaces (ADR 0126).

Alternatives not taken:

- **Projects only, without the Workspace's conversation**, as Claude does: the user must choose a Project for every message. ADR 0126 refused one Bot per Project for this reason. Keeping both answers it.
- **Never build C:** A already limits a message to one Project. The Bot would still carry one client's details into another's work. This is the choice if that is no problem in daily use.
- **The Workspace Bot starts Tasks in a Project by itself, without `pass`:** saves a turn, but two conversations would act on one Project's Threads, and neither knows all of it.
- **Copy each output to a folder of the Project:** it survives any cleanup, but the copy and the repo's file soon differ, and muxa must manage the disk space.
- **List every changed file as an output:** complete, but a code Task changes many files. The agent already names the ones to look at.
- **One Bot over all Workspaces** instead of the filing run: one conversation, but one agent would need every Workspace's access, or could not read the work it talks about. ADR 0075 keeps access per Workspace.
- **A third level in the tree for Workspaces:** D1 makes a Workspace only a label.
- **Tasks as a third level:** the Focus sidebar shows Tasks by repo, and the Thread's page lists its own.
- **Keep waiting Threads visible under a closed Project:** no extra tap, but the Project would not look closed.
- **Remember the last Workspace**, as today: free, but the message goes to the wrong place when the user forgets to switch.

## Not decided

- Finding the place across several hosts (D5).
- Files the user adds to a Project for all its Tasks, which Claude's Context tab also holds.
- Instructions per Project. Today its description and memory do this.
