# 0135: A Task and its Thread pick their agent

## Status

Proposed (2026-12-27). Extends ADR 0113, 0115 (fallback), 0123 (Threads), 0124 and 0125 (Workspace Bot). It replaces the rule that `agent: "codex"` needs a Codex Workspace.

## Context

- Which agent runs a Task was a setting of the Workspace. The user could only keep the primary agent when a Task would fall back.
- The user wants Codex for one piece of work and Claude Code for the next, in one Workspace, from the screen, the Workspace Bot and the CLI.
- Work goes on in a Thread. Picking the agent again for each of its Tasks is easy to forget.

## Decision

1. **The order is Task, Thread, Workspace.** A Task starts on the agent it names, else on the one of its Thread, else on the Workspace's with its fallback. Nothing picked is the same as before.
2. **A Thread keeps the agent it began with.** The agent named when a Thread is made is stored on it. A later Task that names another agent does not change it.
3. **A pick stays.** When every login of the picked agent is full, the Task starts there anyway, as "Start on Claude anyway" does. muxa never moves it to the other agent. This is also true for a Thread's agent.
4. **One rule on the host** (`crates/muxa-bridge/src/v2/agent_choice.rs`) says whether an agent can start, for the app, the Bot, a plan and the CLI. The agent that is not the Workspace's own is refused before any place is made when:
   - its program is not on the host;
   - the Workspace lists `subscriptions` and none is of that agent, or it lists none and the agent's login folder does not exist;
   - an MCP server of the Workspace does not work with it (ADR 0114 §3).

   The message says what to do. `workspaces` sends the same reason, so the screen shows why an agent is not in the picker.
5. **Its command** is `fallback_command` when the Workspace's fallback is that agent, else `claude` or `codex`. There is no new setting. The login follows the order of `subscriptions`.
6. **Claude in Chrome is for Claude Code only.** `chrome: true` on Codex is refused. In a Codex Workspace, a Task on Claude Code can have it.
7. **Plan mode** on Codex goes through the first prompt, as before.
8. **The Bot** gives `agent` in `start-task`, `plan` and a step of a plan, only when the user names one. The approval shows the agent of each step. A plan with an agent that cannot start does not reach the user. `turn.json` tells the Bot the agents and each Thread's pick, and repeats the rule, because a Bot that already runs does not read a new `TASK.md`.
9. **A talk with a Bot** runs on its Workspace's agent. Another one is refused.
10. **A running Task never changes its agent.** A restart, a resume and an adopted place with a live agent keep it.

## Compatibility

- The protocol only adds fields. A Thread from before has no agent and follows the Workspace.
- An older app shows no picker. Its "Start on Claude anyway" is a pick, so a new Thread keeps it.
- An older host sends no `agents`, so a new app shows no picker there.

## Consequences

- The login check is for a login folder, not for a valid login. An agent that is logged out still starts and asks for a login in its terminal.
- An SSE server or a header that Codex cannot use now stops a Codex start before its places are made, also in a Codex Workspace.
- Alternatives not taken:
  - The last pick changes the Thread: one Codex Task for a small job would move all later work.
  - Fall back from a pick when it is full: the user named the agent, and a silent change hides that.
  - A command for each agent in the settings: `fallback_command` already has the only one that differs.
