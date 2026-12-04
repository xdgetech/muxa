# 0114: Bots and Routines on Codex

Status: accepted and built (2026-12-05); proposed 2026-12-04. It amends ADR 0082 ("Codex Bots are refused, as Codex Routines are") and ADR 0113 §5. It needs ADR 0112's slice L0 and its Codex delivery (L3).

## Context

- The user wants the Claude-to-Codex fallback (ADR 0113) to move Bots and Routines too, instead of making them wait for Claude's reset.
- `runner.rs` refuses a Codex Routine: "a Routine on herdr-core needs Claude Code; Codex Routines are not supported yet". `runs_codex` in `records/workspaces.rs` decides it. The reason is in the comment above the refusal: a run acts on `done`, and only OSC 7501 reports it. Nobody has checked whether Codex sends OSC 7501 (`docs/findings/session-backends.md`).
- A Bot's runs and team members use `--permission-mode dontAsk` with allow and deny rules (ADR 0088, ADR 0090). Claude Code refuses any tool without an allow rule. Codex has no rules per tool. It has `sandbox_mode`, `approval_policy`, network access, web search, and `enabled_tools`/`disabled_tools` per MCP server.
- `v2/mcp.rs` gives MCP servers only to Claude Code, through `--mcp-config` and `--strict-mcp-config`.
- These already work for any agent:
  - A Bot's Soul and memory go into the run's `TASK.md` (`routines/brief.rs`). The run returns its new memory in `output.json`.
  - Chat follows a Codex agent by its folder (c7004bcb).

## Decision

### 1. The done signal for Codex

L0 checked three sources (`docs/findings/shared-library.md`). **The first one works, so muxa uses it.** Codex sends `state=done:app=codex` at a turn's end (T2), and `notify` fires in the TUI and in `exec` (T1, X9). The other two stay as fallbacks if a later Codex stops sending OSC 7501:

1. **OSC 7501 from Codex itself.** If herdr-core shows `status.state = done` for a Codex terminal after a turn, the runner works as it does for Claude, with no new code.
2. **Codex `notify`.** The run gets `-c 'notify=["<muxa-bridge>","agent-done","--run","<run id>"]'`. Codex runs that program when a turn completes.
   - `muxa-bridge agent-done` tells the daemon "done" for that run, on `server.sock`.
   - It reads only the event's `type` and its thread id. The payload also carries the last assistant message, which never reaches a log or a file (invariant 4).
   - It is the same signal in the TUI and in `codex exec`, if L0 shows that `notify` fires in both.
3. **`codex exec` exits.** A Routine run without a Bot is one turn, so the process's exit is its done.
   - This works only for unattended one-turn runs. A Bot talk must stay interactive, so it needs signal 1 or 2.
   - With `exec`, the user cannot answer anything in the pane. `approval_policy = "never"` (§2) makes that safe: a step that needs approval fails instead of waiting.

So R1 needs no new signal. L0 (T2) showed that Codex sends OSC 7501 by itself, so `runs_codex` and its refusal go. An agent that is neither Claude Code nor Codex was never refused and still is not; its run ends only if it sends OSC 7501.

### 2. A Bot's rules become a Codex policy

A pure function in `records/bot_codex.rs` maps the Workspace's Bot rules to Codex `-c` options. The Codex side may only be stricter than the Claude side, with the one exception in the consequences.

| Claude rule | Codex option |
|---|---|
| `dontAsk`: a tool without an allow rule is refused | `approval_policy = "never"`: an action that needs approval fails |
| A run may write its run folder and its places | `sandbox_mode = "workspace-write"`, cwd the run folder, `sandbox_workspace_write.writable_roots` = the places that are not read-only, with `exclude_tmpdir_env_var` and `exclude_slash_tmp` (L0: `$TMPDIR` is writable otherwise) |
| `read_only = true` (ADR 0082 §5): `Edit` denied everywhere | The same sandbox with no writable roots but the run folder, since `output.json` goes there. The shell cannot write elsewhere either, which is stricter than Claude |
| `WebSearch` allowed | `web_search = "live"`; otherwise web search is off |
| `WebFetch` allowed | Nothing. Codex has no fetch tool. `sandbox_workspace_write.network_access` stays `false`, because a shell with network can send as well as read |
| `mcp__<server>__<tool>` allowed | `mcp_servers.<server>.enabled_tools` lists the tool, and `mcp_servers.<server>.tools.<tool>.approval_mode = "approve"` lets it run under `approval_policy = "never"` (L0: without it the call fails) |
| `mcp__<server>__<prefix>*` | Nothing. L0 showed that `enabled_tools` takes exact names only. The rule does not apply on Codex, and Settings says so. To keep the tools, write each one out by name |
| A deny rule on a tool | `disabled_tools` on its server. A deny on a path leaves that path out of `writable_roots` |
| `mcp__claude_ai_*` (claude.ai connectors) | Nothing. Codex has no claude.ai connectors |
| `Bash(…)` allowed | Nothing. Codex runs shell commands inside the sandbox |

**When a Bot can run on Codex.** It can when its Workspace does not set `claude_connectors`. Otherwise it would lose tools it relies on, so it stays on Claude and waits. Without `claude_connectors`, a rule that names a claude.ai connector allows nothing on Claude either (`--strict-mcp-config`), so it does not keep a Bot on Claude. The default Bot rules (ADR 0090) name connectors, so this matters. The answer depends on the Workspace only, so Settings shows it on the Workspace as "Bots on Codex", with the rules that do not apply.

**A talk asks.** A talk's user is there to answer, so a talk on Codex gets `approval_policy = "on-request"`. Runs and team members get `never`.

**A Routine run without a Bot** gets `--sandbox workspace-write --ask-for-approval on-request`, unless its command sets its own sandbox or approvals. muxa relies on these flags to skip Codex's trust question in a new folder. That is not verified yet (`docs/findings/shared-library.md`, T4).

### 3. Connections and MCP servers for Codex, without writing into the login

- The servers go on the command line as `-c mcp_servers.<name>.…` options, from the same `[[workspace.mcp]]` records as `.muxa/mcp.json`.
- **Secrets stay in the env.** A stdio server gets `env_vars = ["<VAR>", …]`, which forwards those names from the agent's env, where connections already put the values (ADR 0069). An HTTP server gets `bearer_token_env_var`. The command line carries names, never values (invariant 5).
- **The Workspace's servers only, like `--strict-mcp-config`.** muxa reads the server names (not their env) from the login's `config.toml` and turns each one off with `-c mcp_servers.<name>.enabled=false`. Reading `config.toml` is not reading a credential.
- **Why not write `config.toml` in `CODEX_HOME`.** That folder is the login's (ADR 0112 §1). One login serves several Workspaces, and a file written for one Workspace would reach the others. L0 showed that `-c` carries server tables, `env_vars` and per-tool approval (X4, X7), so muxa writes no file in a login folder.
- An SSE server cannot reach Codex. The start is refused, and so is `fallback` beside one.
- A header that is exactly `${VAR}`, or `Bearer ${VAR}` for `Authorization`, names its variable. Any other `${…}` header is refused, because Codex would send it as written.
- This also lifts the MCP refusal for Codex Tasks (ADR 0113 §1).

### 4. What already works

- The Soul, the memory and the brief go in through `TASK.md`. The new memory comes back in `output.json`, through `SoulFiles::write_memory`.
- A talk's Bot prompt goes into `developer_instructions`, joined with the Library's instructions (ADR 0112 §3). For Claude it goes through `--append-system-prompt`.
- Chat follows the Codex agent by its folder.
- The Library's instructions, skills and memory reach Codex as in ADR 0112.

### 5. Fallback for Bots and Routines (amends ADR 0113 §5)

With the Workspace's `fallback = "codex"`, these start on Codex instead of waiting for Claude's reset (ADR 0103 S4), when the Claude login they would use is full:
- a Routine run;
- a Bot's run, talk or team member, if the Bot can run on Codex (§2).

The rest of ADR 0113 holds:
- Only a start picks the agent. A running run, a talk in progress and a restart keep the agent and the login they started with.
- A team lead and its members each pick when they start. A team can mix agents.
- A Bot that cannot run on Codex waits, as today.
- The Capture assistant stays on Claude.

### Build order, after ADR 0112 L0 and L3

| Slice | What |
|---|---|
| R1 | The done signal L0 picked. `runs_codex` and its refusal go. Routine runs on Codex |
| R2 | The rules-to-Codex mapping and Bots on Codex. Settings' "On Codex" view |
| R3 | MCP servers through `-c`. The MCP refusal goes, also for Tasks |
| R4 | Fallback for Bots and Routines. The wire and both demo servers. The Bot's and the Routine's agent in the apps |

## Consequences

- Unattended work keeps running while Claude is full, on the same Workspace, Soul, memory and Library.
- **A Codex Bot can read more than a Claude Bot.** Under `dontAsk`, Claude refuses any shell command without a rule. Codex runs shell commands inside its sandbox, so it can read files outside the Workspace. It cannot write outside its writable roots. With network off and only allowed MCP tools, it has no way to send what it reads. `SECURITY.md` says so.
- A Codex Bot has no `WebFetch` and no claude.ai connectors. Settings lists what it lacks.
- The daemon gets a new caller on `server.sock` (`agent-done`) if `notify` is the signal. It accepts only a run id that the daemon started, and only "done".

## Alternatives not taken

- **`codex app-server` and its `turn/completed` events** (ADR 0028, removed in C3). It gives the best signal, but it needs a second client, a thread store and its restart rules. Signals 1 to 3 are smaller.
- **Write the Workspace's MCP servers into the login's `config.toml`.** See §3.
- **Let Codex Bots use `danger-full-access` to match Claude's tools.** That loses the sandbox, which is what bounds a Codex Bot.
