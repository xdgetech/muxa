# Claude Code's MCP config flags: what muxa relies on

muxa gives a Claude Code agent every MCP server of its workspace (ADR 0069, 0075, `crates/muxa-bridge/src/v2/mcp.rs`). These facts come from Claude Code's documentation (`code.claude.com/docs/en/mcp` and `/cli-reference`), read 2026-11-22. Rows marked *docs* were not probed against a binary; no repro script checks them yet, because a probe needs a Claude Code login. Re-check them after a Claude Code upgrade.

| Fact | Source |
|---|---|
| `--mcp-config <file>` loads MCP servers from a JSON file of the shape `{"mcpServers":{"<name>":{...}}}`. | *docs* |
| `--strict-mcp-config` skips the servers configured in places such as `.mcp.json`, `~/.claude.json` or a plugin, and loads only the ones from `--mcp-config`. | *docs* |
| A server entry is `{"type":"stdio","command","args","env"}`, or `{"type":"http"\|"sse","url","headers"}`. An entry with a `url` and no `type` is an error. | *docs* |
| `${VAR}` and `${VAR:-default}` expand in a server's `command`, `args`, `env`, `url` and `headers`. The docs describe this for `.mcp.json`; muxa assumes the same for a `--mcp-config` file. | *docs*, assumption for `--mcp-config` |
| An unset `${VAR}` with no default is kept as the literal text, and the config still loads. | *docs* |
| In a remote server's `url` and `headers`, Claude Code's own and the cloud provider's credentials (`ANTHROPIC_API_KEY`, `ANTHROPIC_AUTH_TOKEN`, `AWS_BEARER_TOKEN_BEDROCK`, `NPM_TOKEN`, `HTTPS_PROXY`, …) read as empty. Other names, such as `LINEAR_API_KEY`, expand. | *docs* |
| A claude.ai connector is hidden when a configured MCP server points to the same endpoint; with that server gone, the connector shows in `/mcp` again. muxa relies on this for ADR 0117. | *user report* (open: a human checks it in `/mcp`, see below) |
| The docs do not say whether claude.ai connectors still load under `--strict-mcp-config`. `ENABLE_CLAUDEAI_MCP_SERVERS=false` turns them off; servers from `--mcp-config` are not affected by it. | *docs* (open) |

## What muxa does with it

- The file is `.muxa/mcp.json` in the working place, passed by absolute path. A connection's variable appears only as `${VAR}`; the value goes into the agent's environment.
- In a workspace that lists any `[[workspace.mcp]]`, every Claude Code agent gets `--strict-mcp-config`, also with no servers on (`{"mcpServers":{}}`), so the servers of the user's own config do not load (ADR 0069, §5; ADR 0117). A workspace without any gets no MCP flags. `claude_connectors = true` leaves out the strict flag (ADR 0087).
- A server with `enabled = false` is not in the file (ADR 0117). To check the connector row: in a scratch Workspace with `claude_connectors = true`, add a server with the connector's URL and start a Task; `/mcp` shows the server and not the connector. Turn the server off, restart the Task, and `/mcp` shows the connector.
- A connection whose variable is one of the names that read as empty cannot authenticate a remote server through `headers`. Give it a name of its own.
- Codex: muxa gives it the servers that are on as `-c mcp_servers.<name>.*` options and turns off each of the login's servers with `-c mcp_servers.<name>.enabled=false` (ADR 0114 §3). A server that is off is not given, so it stays absent (ADR 0117).
