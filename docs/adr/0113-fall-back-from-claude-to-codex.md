# 0113: A Workspace can fall back from Claude to Codex

Status: accepted and built (2026-12-05); proposed 2026-12-04. ADR 0114 lifts its MCP refusal and moves Bots and Routines too. It amends ADR 0103 §4, "a Claude agent never falls back to a Codex login". It needs ADR 0112's Codex delivery (slice L3). ADR 0115 adds the reverse direction. ADR 0135 lets a Task name either agent.

## Context

- The user has a Claude Team Premium login and is adding a ChatGPT login for Codex.
- When every Claude login in a Workspace's list is at its limit, new Tasks fail or wait, although the Codex login has room.
- The user asked for the switching mechanism only, per Workspace and off by default.
- What only Claude Code can do in muxa today:
  - MCP servers: `v2/mcp.rs` refuses them for Codex.
  - Claude in Chrome (ADR 0107).
  - Plan mode: `launch.rs` `plan_line` adds the flag for Claude only.
  - Bots and Routines: Codex Bots and Codex Routines are refused (ADR 0082).

## Decision

1. **The setting.**
   - `[workspace.agent] fallback = "codex"` in `workspaces.toml`. When it is unset, fallback is off.
   - Settings › Workspace › Agent has the switch "When every Claude login is full, start new Tasks on Codex".
   - The Codex command is `codex`. `[workspace.agent] fallback_command` overrides it.
   - The loader refuses `fallback` in three cases, each with its reason:
     - The Workspace's `subscriptions` list has no Codex subscription.
     - The Workspace's agent is not Claude Code.
     - The Workspace lists MCP servers. Codex gets none yet. ADR 0114 §3 lifts this refusal.
2. **When it acts.** It acts only when a new Task starts, and only when the Claude login that start would use is at or above 95% (ADR 0103 §4).
   - With `switch_subscriptions` on, that means every Claude login in the list is full.
   - With `switch_subscriptions` off, it means the first Claude login is full.
   - A login with no data yet does not count as full.
   - The Codex login comes from the same list, by the same rule.
   - When the Codex login is full too, the start stays on Claude, with today's warning.
   - Every start decides again. Once a Claude login resets, new Tasks go back to Claude.
3. **Running agents never switch.**
   - A restart, `--continue` or resume uses the agent and the login on the ended agent's `muxa.subscription` label (ADR 0103 §5). A Claude Task stays on Claude while Claude is full, and a Codex Task stays on Codex.
   - A Task Loop waits on its own agent's login (ADR 0103 S4).
4. **Start Task.**
   - The one line of ADR 0103 §4 names the agent and the reason, for example "Codex · chatgpt-plus 12% — Claude logins full until 14:00". **Change** offers "Start on Claude anyway".
   - A start that needs Claude stays on Claude and says why. Today that is Claude in Chrome.
   - A plan-first start on Codex says "Codex plans by its prompt". `TASK.md` asks the agent to plan and wait.
   - The Task's row and page show the agent.
5. **Bots, talks, Routines and the Capture assistant stay on Claude for now.** When their Claude logins are full, they wait for the reset (ADR 0103 S4), as today. ADR 0114 §5 moves Routines and the Bots that can run on Codex to Codex. The Capture assistant stays on Claude.
6. **What a Codex agent gets** (ADR 0112 §3):
   - The user's and the Workspace's instructions and rules, through `developer_instructions`.
   - The head of the shared memory, and the rule to write to the same memory folder.
   - The user's skills, through `~/.agents/skills`.
   - The Workspace's skills and the repo's `.claude/skills`, by an index.
   - The repo's `CLAUDE.md`, through `project_doc_fallback_filenames` where the repo has no `AGENTS.md`.
   - The same `TASK.md` contract (ADR 0015).
   - Connections, as env (ADR 0069).
7. **Wire, additive.**
   - The Start Task preview and the Task carry the agent and the reason.
   - The Settings view and `workspace-update` carry `fallback`.
   - `protocol/PROTOCOL-v2.md`, the Rust, Swift and Kotlin types and both demo servers change together.

### Build order, after ADR 0112 L3

| Slice | What |
|---|---|
| F1 | The loader with its refusals. The agent pick at a new start (`v2/tasks.rs` `login` and `agent_command`, `records/subscriptions.rs`). A restart keeps the label |
| F2 | The wire and both demo servers |
| F3 | The apps: the Workspace switch, the Start Task line and "Start on Claude anyway", and the agent on the Task |

## Consequences

- New Tasks keep starting while Claude is full. They run on another vendor, with the same Library and the same `TASK.md`.
- A Workspace's Tasks can run on two agents at once. Chat, agent states and approval cards already work for both adapters.
- A Task started on Codex stays on Codex after Claude resets. To move it, the user starts a new Task.
- A Workspace with MCP servers cannot use fallback until Codex gets MCP servers.

## Alternatives not taken

- **Move a running Task to Codex when Claude fills up.** The conversation cannot cross agents, and a switch mid-turn loses work.
- **Fall back for Bots and Routines in this ADR.** Codex Bots and Routines are refused today. ADR 0114 adds what they need: a done signal, a permission mapping and MCP servers.
- **Fall back by default.** Codex is another vendor with other tools. The user turns it on per Workspace.
