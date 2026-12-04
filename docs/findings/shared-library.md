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
| X1 | `-c developer_instructions` reaches the model in `codex exec` | FAIL once (2026-12-04, codex-cli 0.172.0). Unclear: the reply held the X2 word only. Rerun with `MUXA_REPRO_KEEP=1` |
| X2 | `project_doc_fallback_filenames=["CLAUDE.md"]` reads a repo's `CLAUDE.md` | PASS (2026-12-04) |
| X3 | A symlinked skill in `~/.agents/skills` is found with the `CODEX_HOME` given (the developer's run used the default `~/.codex`) | FAIL once (2026-12-04). Unclear, as X1 |
| X4a–d | `-c mcp_servers.*`: exact `enabled_tools`, a hidden tool, a pattern in `enabled_tools`, and `enabled=false` | X4a FAIL, X4b PASS, X4c FAIL, X4d PASS (2026-12-04). No probe tool was named at all, so the servers may not have started. X4b and X4d prove nothing until X4a passes |
| X5 | `codex exec` exit code after one turn, and after a refused write | after one turn: exit 0 (2026-12-04). After a refused write: not run yet |
| X6a/b | `writable_roots` allows a write outside the cwd. With `approval_policy=never`, the sandbox refuses one outside its roots | not run yet |
| X7 | `env_vars` forwards the agent's env to a stdio MCP server | not run yet |
| X8 | `-c web_search="live"` makes a web search | not run yet |
| X9 | `notify` fires at the end of an exec turn | not run yet |
| T1 | `notify` fires at the end of a turn in the Codex TUI | not run yet |
| T2 | Codex sends OSC 7501 by itself | not run yet |
| T3 | The control: Claude Code sends OSC 7501 outside herdr-core. If it does not, check T2 under herdr-core | not run yet |
