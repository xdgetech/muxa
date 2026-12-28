# 0142: Remove what nothing uses in one command

## Status

Proposed (2026-12-28). Extends ADR 0102 §5. Changes ADR 0102 §6 for iOS Simulators only. Uses the removal of ADR 0141.

## Context

- `disk clean` removes only rows that lose nothing. The rest needs `--force` and each path by name.
- Test and QA scripts leave iOS Simulators. One host had 49, and 19 of them had no iOS version installed any more.
- Some rows said `kept` with no reason. Two of them (18 GB and 661 MB) were Task worktrees where someone had checked out another branch after the Task.

## Decision

1. **`muxa-cli disk clean --unused` takes worktrees, and `--simulators` takes iOS Simulators.** Each works alone or with the other. Both only list until `--yes`. `--force` also takes worktrees with uncommitted or unmerged work.
2. **It is a request of its own, `disk-unused`.** An older host refuses it. A new field of `disk-clean` would be ignored there, and other rows would go.
3. **A worktree is in use, and stays also with `--force`, when:**
   - a live terminal, a paused Task or an open Inbox item holds it, or it is inside such a Task's folder;
   - a Task of an open Thread worked there and is not closed;
   - a process has its working directory there;
   - it is locked, or another worktree is inside it;
   - its Task started in the last 10 minutes, or muxa did not make it and it changed in the last day.
4. **`--force` never loses a commit.** The branch always stays. Each row shows how many files no commit has, how many files are only deleted, and how many commits no remote has. These stay also with `--force`:
   - a worktree on no branch with commits that nothing else has;
   - one with a submodule or another repo inside that has work of its own;
   - one that git can no longer check.
5. **A Task worktree that moved to another branch is not in the bulk.** Someone went on there by hand. `disk` says from which branch to which. The user can name its path with `--force`; the new branch then stays.
6. **A Simulator goes in two cases**: its iOS version is not installed, or a word in its name says a test or QA run made it (`qa`, `test`, `shots`, `smoke`, `mock` and similar). simctl does not record who made one, so there is only the name. These stay:
   - one that is running;
   - one that an iOS QA config names (ADR 0042) or a process has in its arguments;
   - one made or used in the last day;
   - one with an Apple default name, also when its iOS version is not installed;
   - one whose name says nothing. The list gives the `xcrun simctl delete` command.
7. **The host lists first, then checks each row again just before it removes it.** Only rows of both passes go. One that fails says why and the others go on.
8. **When the host cannot tell what is in use, nothing goes.** This is so when it cannot read the terminals, the paused Tasks, the Threads or the processes. A host without Xcode says so and goes on with the worktrees.
9. **A path that is not a row names the nearest row** ("did you mean …"). muxa never corrects it by itself.

Task folders and build folders are not part of `--unused`. A Task folder holds the user's files, and `disk clean` already takes loose build folders.

## Consequences

- Files that git ignores are not counted, as in every other check of muxa. A `.env.local` goes with its worktree.
- A Simulator that someone named "My QA phone" by hand goes. The list shows it first.
- `disk` rows have `why`.

## Alternatives not taken

- **`--force` without paths on `disk-clean`:** the rule "force needs the paths" protects the other rows, such as Task folders.
- **`xcrun simctl delete unavailable`:** it also deletes the ones with Apple's names, and it does not check for a running test.
- **A record of the Simulators that tests make:** each project's scripts would have to write it, and it would not cover those that exist now.
- **Sweep them by itself:** muxa did not make them.
