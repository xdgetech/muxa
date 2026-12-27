# 0115: Agent fallback works in both directions

Status: accepted. Extends ADRs 0113 and 0114. ADR 0135 lets a Task and its Thread name either agent.

A Workspace can use Claude Code or Codex as its primary agent. The same `fallback` setting names the other agent, with `codex` and `claude-code` as valid values. Existing Codex fallback configurations keep their meaning. The optional `fallback_command` defaults to the target’s executable.

New starts use the fallback when every eligible primary login has a current usage window at or above 95% and an eligible fallback login has room. The Workspace’s same-agent login preference controls which logins count. Missing usage data does not establish that a primary login is full. Existing Tasks retain their agent on restart.

Routine runs and Bot starts follow the same selection rule. A new Bot chat uses the Workspace’s primary agent even when fallback is off, provided that agent can apply the Bot policy. Bot policy still governs whether the Bot can use Codex, and the chosen agent applies its own permission mapping. Claude in Chrome and adopted places bypass fallback.

A Bot can pin its primary login with its own subscription list. If that list contains no login for the fallback agent, the Bot uses the Workspace’s logins for that agent. A Bot that lists fallback logins uses those in its own order. Both lists follow the Workspace’s same-agent switching preference.

Settings presents one “Fall back to …” toggle for the current primary agent. The separate same-agent login preference is visible when two or more logins can use it. When switching the primary agent in Settings, an enabled fallback follows the new primary if the Workspace has a login for the other agent. The custom fallback command is cleared because it is specific to its agent.

Verify with fake-host Task launches and restarts in both directions, the Swift and Kotlin usage selection tests, and the client suites against the fake server.
