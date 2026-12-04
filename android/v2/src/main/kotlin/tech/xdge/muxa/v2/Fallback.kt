package tech.xdge.muxa.v2

/** A new Task of a Workspace starts on Codex while every Claude login is full (ADR 0113): on [login], until [claudeFullUntil]. */
data class CodexFallback(val login: String, val claudeFullUntil: Long)

/**
 * Whether a new Task of [workspace] would fall back to Codex, by the host's rule: the Workspace has
 * `fallback = "codex"`, every Claude login in its list is full with current data, and a Codex login
 * there has room. [claudeFullUntil][CodexFallback.claudeFullUntil] is the earliest reset among the Claude logins.
 * A request with `chrome`, an adopted place or `agent: "claude-code"` stays on Claude; the caller knows those.
 */
fun Settings.codexFallback(workspace: String, usage: List<SubscriptionUsage>, nowSeconds: Long): CodexFallback? {
    val ws = workspaces.firstOrNull { it.name == workspace } ?: return null
    if (ws.agent.fallback != SettingsAgent.FALLBACK_CODEX) return null
    fun ofKind(agent: String) = ws.subscriptions.filter { n -> subscriptions.any { it.name == n && it.agent == agent } }
    fun fullUntil(name: String) = usage.firstOrNull { it.name == name }?.fullUntil(nowSeconds)
    val claude = ofKind(Terminal.CLAUDE_CODE)
    if (claude.isEmpty()) return null
    var until: Long? = null
    for (name in claude) {
        val full = fullUntil(name) ?: return null
        until = until?.let { minOf(it, full) } ?: full
    }
    val codex = ofKind(Terminal.CODEX).firstOrNull { fullUntil(it) == null } ?: return null
    return until?.let { CodexFallback(codex, it) }
}
