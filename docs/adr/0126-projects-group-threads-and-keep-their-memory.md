# 0126: A Project groups Threads and keeps its own memory

## Status

Accepted by the developer (2026-12-26), built. Builds on ADR 0112 (Library), 0123 (Threads), 0124 and 0125 (Workspace Bot). ADR 0128 adds a page for each Project.

## Context

- A Workspace can hold unrelated work: a product, a client, accounting. Its Threads stand in one list.
- Every Task of a Workspace shares one memory folder in the Library (ADR 0112 §5). What an agent learns about one client is loaded for the next one.
- Project is only a free-text label of a Routine today.
- Some work has no repo.

## Decision

1. **A Project belongs to one Workspace** and has a name, a short description, and any number of the Workspace's repos, also none. A repo is in at most one Project.
2. **It is defined in `workspaces.toml`** as `[[workspace.project]]`. The apps edit it through `settings-update` (ADR 0074). The Workspace Bot can propose one, and the user approves it.
3. **A Thread is in one Project or in none**, and its Tasks follow it. A new Thread gets the Project the user or the Bot names, else the Project of its first repo. The user can move a Thread.
4. **Memory has four levels:**

   | Level | Holds | Where | Who writes |
   |---|---|---|---|
   | Workspace | Rules and preferences for all work | today's memory folder | Tasks without a Project; the user |
   | Project | Architecture, client facts, specs | `workspaces/<ws>/projects/<name>/memory/` in the Library | the Project's Tasks |
   | Thread | Goal, discussion, decisions | the Thread's log | the host |
   | Task | What it does now | `.muxa/TASK.md` | the Task |

5. **A Task in a Project loads the Workspace's memory and its own Project's memory**, and writes only to the Project's. It is told nothing about other Projects. A Task also gets the goal and the decisions of its Thread in `TASK.md`.
6. **The Workspace Bot knows every Project by name and description.** It gets a Project's memory only for the Threads it works on. It is one conversation, so it can still remember what it read before.
7. **Nothing moves by itself.** Today's memory stays the Workspace's. Threads from before have no Project. The user can start a Project from a repo with one tap.

## Consequences

- The separation is about what muxa loads. It is not a wall: an agent can still read files in the Workspace's root. Work that must be kept apart belongs in two Workspaces.
- Claude Code gets the Project's folder as its auto memory folder and the Workspace's `MEMORY.md` as an instruction. Codex gets both in its instructions, as today.
- The Library's git sync must also carry the Projects' memory folders.
- Alternatives not taken:
  - One Project for each repo, made automatically: no choice to make, but it does not fit work that spans repos or has none.
  - One Bot for each Project: a stronger separation, but the user would have to choose whom to write to.
