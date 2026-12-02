# 0110: Spreading work across hosts

Status: proposed (2026-12-02). A direction: nothing is built until ADR 0109 is in use.

## Context

- The user wants to run work on several machines, not only see it in one app.
- After ADR 0109, the user can already place work by hand: Start Task picks the host. The Workspace must exist on that host.
- What is host-local today:
  - Workspaces (`workspaces.toml`, absolute paths), each host's own clone of a repo, its worktrees and branches;
  - Routines, Bots and their Soul and Memory (`<root>/.muxa/`), the Routine run claim (a file lock in the state dir);
  - connections (the macOS Keychain; a Linux host has none) and agent logins (subscription folders, ADR 0103). The host cannot tell whether a login works.
- No code pushes a branch. ADR 0019 ruled out pushing from a Task Loop. `git.rs` already fetches and tracks `origin/<branch>` when it makes a worktree.
- The same Workspace on two hosts runs each of its Routines twice: each host takes its own claim.
- ADR 0049 and 0066 kept work data on the user's machines. The apps cost $9.99 once, with no server to pay for (`store/RELEASE.md`).

## Decision

1. **The app coordinates. Hosts never talk to each other.** The app holds an SSH connection to each host (ADR 0109). Host-to-host keys or a listener would add trust that ADR 0019 rules out.
2. **A Workspace stays per host.** The app pairs two Workspaces when their repos have the same remote URL (`origin`). Names are not used for this. The pair is used only to:
   - offer Move to;
   - show "also on studio" on a Workspace;
   - suggest a host in Start Task.
   Definitions are not synced: their paths differ, secrets stay in each Keychain, and two hosts writing one Bot's memory would conflict.
3. **Routines and Bots have one home host.** A Routine or Bot gains `host = "<host id>"` in `routines.toml`. A host whose id differs does not schedule it. Without `host`, it runs as it does today.
4. **Move to, by hand first.** On a Task in a git place, Move to › host:
   1. The user or the agent commits. muxa commits nothing by itself.
   2. The source host pushes the Task's branch to the Workspace's remote. This is muxa's first push, and only on the user's request.
   3. The target host starts a Task with that branch. `git.rs` fetches and tracks `origin/<branch>`. The agent starts with the Task's `TASK.md`.
   4. The source Task is paused (ADR 0104), not closed, until the user closes it.
   - A folder Task, or a Task with uncommitted changes, cannot move. The app says why.
5. **Move to lists only hosts that can run the Task:** a paired Workspace, the same connections, and a subscription of the agent's kind. A host that lacks one is listed with the reason.
6. **The Inbox follows the work.** An item belongs to the host where the work runs. The merged Inbox (ADR 0109) shows it with that host's mark.
7. **Placement by load comes last.** Start Task may suggest the connected host with no alerts and the lowest memory pressure (ADR 0105). It only suggests. The user picks.
8. **No hosted worker.** A cloud machine the user runs, with the daemon, is another host after ADR 0109. A paid hosted worker would put work data on muxa's servers and add a server bill to a one-time price. It needs its own ADR if the store model changes.

### Build order, after ADR 0109 is in use

1. The `host` of a Routine and a Bot.
2. Pairing by remote, and "also on" in the Workspace list.
3. Move to: push on the source, start on the target, pause the source.
4. The load-based suggestion in Start Task.

## Consequences

- Each step works with hosts as they are. A host learns no other host.
- Bots and Routines keep one memory and one run per occurrence.
- A moved Task loses its agent's conversation. Its new agent has the branch and `TASK.md`, not the old transcript.
- Pushing becomes something muxa does, on the user's request, for one branch.

## Alternatives not taken

- **Several apps or windows:** no merged Needs you, and nothing moves.
- **Hosts that hand work to each other directly:** host-to-host trust, keys and a listener.
- **Syncing Workspace definitions, Bots and memory between hosts:** different paths, secrets that must not leave the Keychain, and write conflicts.
- **A hosted cloud worker:** see decision 8.
