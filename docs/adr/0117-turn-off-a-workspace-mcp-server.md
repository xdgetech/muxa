# 0117: A Workspace MCP server can be turned off

Status: accepted (2026-12-09). Amends ADRs 0075 and 0087.

## Context

Every agent of a Workspace gets every `[[workspace.mcp]]` server (ADR 0075). The user sometimes wants the claude.ai connector for the same service instead. Claude Code hides a connector when an enabled configured server points to the same endpoint. Until now the only way out was to remove the server and lose its command or URL, headers and connections.

## Decision

1. **`enabled = false` in a `[[workspace.mcp]]` table turns the server off.** Absent means on, so existing files keep their meaning. A server that is off keeps its definition and is still checked when the file loads.
2. **No agent gets a server that is off.** This covers Tasks, Bot talks, Routine and Bot runs, team members, review runs, restarts and fallback starts, on Claude Code and Codex. Bots get no `mcp__<name>` allow rule for it. The `muxa.mcp` label, `usage.json` and the `workspaces` listing name only the servers that are on.
3. **A Workspace that lists servers stays muxa's, even when every server is off.** Claude Code still gets `.muxa/mcp.json` (then empty) with `--strict-mcp-config`, unless `claude_connectors`. On Codex, muxa still turns off the login's servers. Turning servers off never lets the login's own servers in. A Workspace with no servers at all keeps the agent's own config, as before.
4. **On Codex, a server that is off stays absent.** A login server with the same name is still turned off with `enabled=false`.
5. **An SSE server that is off does not block fallback.** Only servers that are on must reach Codex. Turning such a server on while fallback is set is refused, as adding it is.
6. **Older clients cannot turn a server back on.** On the wire `McpSpec.enabled` is sent only when `false`. In `mcp-add`, absent means on. In `mcp-update`, absent keeps the server's state. New clients always send it.
7. **A running agent keeps what it started with** (invariant 2). The change applies when an agent next starts or restarts. Settings says so under the switch.

## Consequences

- With `claude_connectors = true`, turning off a Workspace server lets Claude Code show the connector for the same endpoint at the next start. Without `claude_connectors`, the server is simply gone, and no connector loads.
- An older `muxa-bridge` refuses a file with `enabled = false` (`[[workspace.mcp]]` takes no unknown keys). Downgrading the host means removing the key first.

Verify with the fake-host Task, restart, Codex and Bot-run tests, the settings edit test, and `make test-apple-v2` and `make test-android-v2` against the fake server, which lists one server that is off. The connector case needs a Claude Code login, so a human checks it in `/mcp` (`docs/findings/claude-code-mcp.md`).
