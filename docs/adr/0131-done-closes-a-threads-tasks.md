# 0131: Done closes a Thread's Tasks

## Status

Proposed (2026-12-27), built. The user asked for the rule. The questions in 2 and the plan in 5 are defaults to confirm. Amends ADR 0123 §5 and 0125 §8. Uses the close of ADR 0043 and 0068 §7.

## Context

- A Thread is done when its last Task closes. The other direction did nothing: `thread-done` only set a flag.
- The agents and worktrees of a done Thread stayed. One held 5.2 GB after its work was merged.

## Decision

1. **`thread-done` closes every open Task of the Thread, live or paused, then marks it done.** The host does it with the same close as `close-task`. The apps have no rule of their own.
2. **The host checks every Task before it closes one.** It refuses with `would-lose-work`, and nothing changes, when a Task has:
   - uncommitted changes, or commits that are not merged (ADR 0043 §2);
   - an agent that did not report the end of its turn, also one that waits for an answer or reports nothing;
   - an active Task Loop.

   The message has one line for each such Task. The client asks, then sends `worktree: "force"`.
3. **A request without `worktree` means `remove`.** An older app closes what is safe and shows the message for the rest. A new app on an older host marks the Thread done and closes nothing.
4. **A Task that does not close leaves the Thread open.** The others still close. The error names both groups, and the same request closes the rest.
5. **An open plan stops first, without a question.** Its waiting steps have no work to lose. A start in the Thread and `thread-done` wait for each other, so no step starts late. Open Again does not start the plan again.
6. **The log gets `closed` for each Task, never `approved`.** Its Inbox items and the plan's become Done.
7. **Open Again only opens the Thread.** Removed worktrees do not come back.
8. **Threads that were done before stay as they are.** `thread-done` on a done Thread closes its open Tasks, so the user can clean up one at a time.

## Consequences

- Done on finished work is one tap. Done on unfinished work takes one more answer.
- Folders, read-only repos and a repo's own checkout stay, as with every close.
- `force` covers what the Tasks hold when it arrives, not only what the message showed. `close-task` does the same.
- Alternatives not taken:
  - Each app closes the Tasks one by one: four copies of the rule, and a lost connection stops halfway.
  - A new error code for a working agent: older apps would not know it, and the answer is the same.
  - Close the open Tasks of done Threads at the update: the user did not agree to that when they pressed Done.
