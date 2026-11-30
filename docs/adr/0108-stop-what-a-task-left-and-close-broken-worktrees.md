# 0108: Stop what a Task left, and close broken worktrees

Status: accepted (2026-11-30). It extends ADR 0104 (Pause) and ADR 0043 (closing a worktree).

## Context

Five paused Tasks in one Workspace could not be closed (2026-11-30):

- Dev servers, a watcher and a blob server an agent started kept running after Pause, for hours or days, with their working directory in the Task's worktree. Pause and Close ended only the agent and its shells.
- One worktree was half removed: `.git` was gone, `services/` and `pnpm-workspace.yaml` were left, and `git worktree list` called it prunable. A server still wrote `.next/` files there, which is how the earlier removal failed halfway. Close then failed on every try: `git rev-parse` found no repo in the folder.
- A close of a live Task whose removal failed ended the agent and left nothing listed, so the user could not close it again.
- The local base was 253 commits behind `origin/develop`. When `origin/HEAD` is not set, the merged check compared with the local base only.

## Decision

1. **Pause and Close stop the processes left in the Task's places**, after the agent and its shells ended. A process is stopped when its working directory is inside a folder or branch worktree of the Task and it has no terminal. It gets TERM, then KILL when it still runs 5 seconds later.
   - Never searched: read places, checkouts, main checkouts, and a place that another live terminal or paused Task also uses. When the terminals cannot be listed, nothing is stopped.
   - Never stopped: a process on a terminal (someone's editor or shell), and the daemon and its ancestors.
   - Every terminal of the Task has ended at this point, so what it left has no terminal any more (macOS shows `??`).
2. **A worktree that git still lists is closed whatever is left of it.** The host finds its main checkout from inside the folder, else from the folder's name (`<repos>/.worktrees/<repo>-<branch>`).
   - Whole: as before.
   - Half removed (no working `.git`): closing it would delete files git cannot check, so `remove` is `would-lose-work` and says so. With `force`, the folder goes, then `git worktree prune`, then the branch.
   - Gone: `git worktree prune`, then the branch, merged or forced as before.
   - A folder that no repo lists stays, and the close goes on.
3. **A close whose removal fails keeps the Task paused.** The message says what failed and to close it again. A paused Task's record already stayed; a live Task now gets one, so it stays listed in every app.
4. **The merged check also tries `origin/<the main checkout's branch>`**, so a local base far behind origin does not make a merged branch look unmerged.

The apps change nothing: every app already shows the host's message and offers Remove Anyway on `would-lose-work`, on a live or a paused Task.

## Consequences

- Pause frees what the agent started, not only the agent. A server the user wants to keep must run from a terminal or outside the Task's places.
- A half-removed worktree takes one Remove Anyway.
- A pid that ends during the 5 seconds and is reused by a new process could get KILL. pids grow before they wrap, so this needs tens of thousands of new processes in 5 seconds.

## Alternatives not taken

- **Stop the process trees of the agent and its shells.** A dev server started with `nohup` or by a package manager is reparented to launchd, so the tree no longer finds it.
- **Stop processes on a terminal too.** That would end a user's editor in the folder, with unsaved work.
- **Delete a half-removed worktree without asking.** git can no longer tell whether its files are work, so the user decides.
