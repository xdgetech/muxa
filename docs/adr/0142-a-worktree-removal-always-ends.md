# 0142: A worktree removal always ends

## Status

Proposed (2026-12-28). Changes how ADR 0043, 0068 §7, 0102 §3 and 0108 remove a worktree. The checks before a removal stay.

## Context

- `git worktree remove` deletes the files one by one. muxa stops any git command after 20 seconds. A worktree of 3.4 GB took longer, so the sweep stopped it halfway: 651 tracked files were gone and the rest stayed.
- The next sweep saw 651 deleted files as uncommitted changes. It kept the worktree and asked the user about work that was not there.
- Deleted files alone do not show who deleted them. The user may have.
- The sweep also did not know about paused Tasks. A paused Task whose worktree was clean and merged could lose it.

## Decision

1. **The folder is renamed first, in one step**, to `.muxa-removing-<id>-<name>` beside it. It is on the same disk, so the rename takes no time at any size. Then git forgets the worktree, the branch goes, and a thread deletes the files. Close Task, Approve, Done on a Thread, the sweep and `disk-clean` all use this.
2. **A record comes before the rename**, in `<state dir>/removals.json`: the paths, the branch and its commit. It goes when the files are gone.
3. **Each sweep first finishes the recorded removals.**
   - Renamed: git forgets the worktree, the branch goes if it still points to the recorded commit, and the files go.
   - Not renamed yet: nothing was removed. The record goes, and the usual checks decide again.
   - A worktree made again at the old path stays, with its branch.
4. **A worktree with missing files and no record is the user's.** It stays and the Inbox asks, as before.
5. **The checks run again just before the rename**, because git no longer checks the folder itself. A worktree locked with `git worktree lock` always stays.
6. **A paused Task holds its places** (`held: "paused"`). So does an open Inbox item that names a place, and a Task holds the worktrees inside its folder. When `paused.json` cannot be read, the sweep and `disk-clean` remove nothing.

## Consequences

- A close answers at once, also for a large worktree. The disk space comes back a little later.
- A host that stops while it deletes files goes on at its next start.
- Worktrees that an older version left half removed have no record. The user removes them with `muxa-cli disk clean --yes --force <path>`.
- An older host does not read `removals.json`. Its `.muxa-removing-…` folders stay until a newer host runs.

## Alternatives not taken

- **A longer time limit.** Any limit is too short for some worktree, and a stopped host has the same problem.
- **Delete the build output first.** It makes the git step shorter, but the removal can still stop halfway.
- **Remove a worktree whose only changes are deleted files.** The user may have deleted them.
