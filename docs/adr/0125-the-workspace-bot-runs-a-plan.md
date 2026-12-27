# 0125: The Workspace Bot runs a plan the user approved

## Status

Accepted by the developer (2026-12-26) and built. Builds on ADR 0123 (Threads) and 0124 (Workspace Bot).

## Context

- The Workspace Bot starts one Task per message and then waits (ADR 0124). The user must read each result and write the next message.
- Larger work needs several Tasks, some at the same time and some in order. Someone must check each result against the goal.
- A Bot that wakes by itself can start agents without end. Each agent costs tokens and holds a worktree.

## Decision

1. **A Thread can have a plan.** The Bot writes it with a new action, `plan`: up to 8 steps, each with a title, a goal, a place and the steps it waits for. One simple request still starts one Task at once, without a plan.
2. **The user approves the plan once**, as a Decide item in the Inbox that shows every step. Approval allows the Bot to start exactly these steps without another message. A changed or added step needs a new approval.
3. **The host starts the steps.** It starts each one when the steps it waits for are accepted, with at most 3 at work in the Workspace. The Bot does not have to be awake for this.
4. **The host wakes the Bot on four events of a step:** a review request, a failure, the user's reply in the Inbox, and the end of the last step. Several events that come together make one wake. A step whose agent rests for a minute without a review counts as a review request, so a plan never stops in silence. A Bot that does nothing about a step is told again after 5 minutes. Routines and updates from outside come later.
5. **The Bot reviews first.** On a review request it reads the result against the step's goal. It then either accepts the step or asks for a change, at most 2 times for each step. After that the review goes to the user with the Bot's note. The Bot reads the step's diff from a file the host writes, so it needs no command.
6. **The user decides at the end.** Accepting a step only lets the next one start. The Bot never merges, approves, closes or removes a Task. The Inbox gets one Review item for the whole Thread when every step is accepted.
7. **The Bot stops and asks** when a step fails twice, when it needs a step that is not in the plan, or after 20 wakes for one Thread without a message from the user.
8. **Stop is one tap.** It ends the plan and wakes nothing more. Running Tasks stay, and the user closes them. Reviews the Bot had not answered go to the Inbox. Closing a step's Task also ends the plan. Marking the Thread done ends it and closes its Tasks (ADR 0131).

## Consequences

- The user approves twice for larger work: the plan and the result.
- A step that builds on another one starts from that step's branch, because nothing is merged before the user approves.
- The plan and the wake count must survive a restart of the daemon, so they are kept with the Thread. Today's turns are in memory only.
- Alternatives not taken:
  - The Bot starts steps without an approved plan: fewer taps, but one wrong split starts many agents.
  - The user reviews every step: safe, but it leaves the user as the coordinator, which this phase should end.
