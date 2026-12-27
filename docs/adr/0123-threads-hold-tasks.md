# 0123: A Thread is the user's piece of work, and holds its Tasks

## Status

Accepted by the developer (2026-12-26) and built. Adds to ADR 0068 and 0071.

## Context

- A Task is one agent in its places. It is what the user names, follows and closes today, so one piece of work that needs two agents is two unrelated rows.
- A live Task has no record (ADR 0071). After Approve nothing says what was asked, answered or decided.
- The Workspace Bot will need a place to attach a message to existing work, and to start several Tasks for one goal.

## Decision

1. **A Thread is a record on the host**, in `<state dir>/threads.json`: id, Workspace, title, goal, open or done, its Tasks and its log. It is written atomically, as `inbox.json` is.
2. **A Task belongs to exactly one Thread.** The Thread's record names the Task by its agent's terminal id and working place. A restart or resume moves the id, as it does for Inbox items. There is no new label, because muxa cannot add one to a terminal that already runs.
3. **`start-task` takes an optional `thread`.** Without it, the host makes a Thread with the Task's title and goal. Older apps keep working.
4. **The log keeps what the user and the work said to each other:** the goal, each review summary, each reply, and the approval. It holds no terminal output and no transcript, has a size limit, and never reaches the daemon's log (invariant 4).
5. **A Thread is done when its last open Task is approved or closed.** A new Task in it opens it again. The user can also mark it done, which closes its open Tasks (ADR 0131).
6. **Migration:** when the daemon starts, each live or paused Task without a Thread gets one with its title. No terminal, worktree or `.muxa/TASK.md` changes.
7. **Talks with a Bot, Routine runs and team members get no Thread** until the Workspace Bot is designed.
8. **The apps group a Workspace's Tasks by Thread** only when a Thread has more than one. One Task looks as it does today. The phones group a Workspace's card and the Mac groups each repo's rows. The tablets list Tasks by state, so they do not group.
9. **A Thread opens as a sheet** from a Task's menu and from an Inbox item's menu, also a Done one. It shows the Tasks and the log, starts another Task in the Thread, and marks it done or open.

## Consequences

- Work keeps its history after its worktree is removed.
- `threads.json` holds the user's words. It stays on the host, readable by the user only.
- Alternatives not taken:
  - A file in the Workspace's repo: private discussion could be committed, and a Workspace may have no repo.
  - A Thread as a label only: it is lost when the last terminal ends.
  - A Thread that only the user closes: every small fix would need a second step after Approve.
