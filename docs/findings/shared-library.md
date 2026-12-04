# Shared Library and Codex Bots: what the agents do (ADR 0112 L0, ADR 0114)

The checks are in `scripts/repro/shared-library.sh`. They need a real login, so the developer runs them with `MUXA_REPRO_LOGIN=1`:

```
MUXA_REPRO_LOGIN=1 scripts/repro/shared-library.sh claude <CLAUDE_CONFIG_DIR>
MUXA_REPRO_LOGIN=1 scripts/repro/shared-library.sh codex <CODEX_HOME>
MUXA_REPRO_LOGIN=1 scripts/repro/shared-library.sh tui <CODEX_HOME> [<CLAUDE_CONFIG_DIR>]
```

How the checks work:
- Each check plants a random `CANARY-…` word in a throwaway folder and looks for it in the agent's reply. The script prints only PASS, FAIL or UNCLEAR.
- `codex` adds one symlink to `~/.agents/skills` and removes it at exit.
- Run the three commands one at a time. The TUIs of `tui` drew over the last lines of the run before it, twice.
- A check that reads the model's list can fail when the model words its reply oddly. Run it again before acting on one FAIL. `MUXA_REPRO_KEEP=1` keeps the throwaway folder and prints each reply and the event types.

Checked without a login (codex-cli 0.172.0, an empty `CODEX_HOME`, `codex features list`):
- Every `-c` override the script uses loads.
- A wrong `sandbox_mode` value stops the start ("failed to load bootstrap configuration").
- An unknown key under `mcp_servers.<name>` is accepted without a word. So the load alone does not prove that `env_vars` or `enabled_tools` work. X4 and X7 check them.

| Id | Claim | Result |
|---|---|---|
| C1a/b | `--add-dir` loads skills from `<dir>/.claude/skills`: a plain folder, and a symlinked one | PASS (2026-12-04, the developer's default login, Claude Code 2.1.336) |
| C2a/b/c | With `CLAUDE_CODE_ADDITIONAL_DIRECTORIES_CLAUDE_MD=1`, the added dir's `CLAUDE.md` and `.claude/rules` load. Without the variable they do not | PASS: C2a, C2b and C2c (2026-12-04) |
| C3a/b | `autoMemoryDirectory` set through `--settings`: `MEMORY.md` is read there and memory is written there | PASS: read and written there (2026-12-04) |
| X1 | `-c developer_instructions` is followed in `codex exec` (it adds a last line) | PASS (run 3, 2026-12-04, codex-cli 0.172.0): every reply ended with the line. Run 1 had asked Codex to repeat its instructions, and it refused: "The other requested details are private instruction and tool metadata." |
| X2 | `project_doc_fallback_filenames=["CLAUDE.md"]` reads a repo's `CLAUDE.md` | PASS (2026-12-04) |
| X3 | A symlinked skill in `~/.agents/skills` is used with the `CODEX_HOME` given (the developer's run used `~/.codex`) | PASS (run 3): Codex returned the skill's word. Run 1 refused, as X1 |
| X4a–d | `-c mcp_servers.*`: an exact `enabled_tools` name runs, a tool outside it does not, a pattern in `enabled_tools`, and `enabled=false` | Run 3: X4a, X4b and X4d PASS. **X4c FAIL: `enabled_tools` takes exact names only**, so `pglob_get*` exposed nothing. Run 2 showed that, without `approval_mode = "approve"`, a call fails with "MCP tool call requires approval, but approval policy is never". Codex rejects a wrong value for that key. The login's own MCP servers load too (a Sentry server failed on OAuth in the log) |
| X5 | `codex exec` exit code after one turn, and after a refused write | exit 0 after one turn, and exit 0 after a turn with a refused write and an unavailable tool (2026-12-04). The exit code says the turn ended, not that it succeeded |
| X6a/b | `writable_roots` allows a write outside the cwd. With the tmp excludes and `approval_policy=never`, the sandbox refuses one outside its roots | PASS (run 3). Run 2, without the excludes: a write to a folder under `$TMPDIR` outside the roots **succeeded**. `workspace-write` makes `$TMPDIR` writable, so muxa must set `sandbox_workspace_write.exclude_tmpdir_env_var` and `exclude_slash_tmp` |
| X7 | `env_vars` forwards the agent's env to a stdio MCP server | PASS (run 3): `pexact_get` returned the env's canary |
| X8 | `-c web_search="live"` makes a web search | PASS: two `web_search` events (2026-12-04) |
| X9 | `notify` fires at the end of an exec turn | PASS: `agent-turn-complete` once per turn, two exec turns (2026-12-04) |
| T1 | `notify` fires at the end of a turn in the Codex TUI | PASS (2026-12-04): `agent-turn-complete` in the Codex TUI |
| T2 | Codex sends OSC 7501 by itself | PASS (2026-12-04, codex-cli 0.172.0): Codex sends OSC 7501 by itself, with no query first, in this order: `state=idle:app=codex` at start, `state=working:app=codex` during the turn, and `state=done:app=codex` when it ends. That is the `done` the runner waits for |
| T3 | The control: Claude Code sends OSC 7501 outside herdr-core. If it does not, check T2 under herdr-core | PASS (2026-12-04, Claude Code 2.1.336): the control sends the same reports outside herdr-core: `blocked` (the trust question), `clear`, `idle`, `working`, `done`, `clear`, `clear`. So T2 holds without herdr-core |
| T4 | Codex started with `--sandbox workspace-write --ask-for-approval on-request` in a folder it never saw skips the trust question, so a Routine run starts without anyone answering | **Unverified.** muxa relies on it for Codex runs and Bots (ADR 0114). Neither the docs nor a run confirm it yet; `tui` checks it |
