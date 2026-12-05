package tech.xdge.muxa.app.next

import tech.xdge.muxa.v2.AgentKind
import tech.xdge.muxa.v2.BotsOnCodex
import tech.xdge.muxa.v2.AgentFallback
import tech.xdge.muxa.v2.Settings
import tech.xdge.muxa.v2.SubscriptionUsage
import tech.xdge.muxa.v2.agentFallback

/** Whether a new Task of [workspace] would fall back. */
fun Settings.taskFallback(workspace: String, usage: List<SubscriptionUsage>, chrome: Boolean, nowSeconds: Long): AgentFallback? =
    if (chrome) null else agentFallback(workspace, usage, nowSeconds)

/** `Codex · chatgpt 12% — Claude logins full until 14:00`. [time] formats Unix seconds. */
fun fallbackLine(f: AgentFallback, usage: List<SubscriptionUsage>, nowSeconds: Long, time: (Long) -> String): String {
    val window = usage.firstOrNull { it.name == f.login }?.windows?.firstOrNull()?.takeIf { !it.hasReset(nowSeconds) }
    val login = listOfNotNull(f.login, window?.let { "${it.usedPercent}%" }).joinToString(" ")
    return "${f.target.shortName} · $login — ${f.primary.shortName} logins full until ${time(f.primaryFullUntil)}"
}

internal val AgentKind.shortName: String get() = if (this == AgentKind.CLAUDE) "Claude" else title

/** Whether a Workspace's Bots follow it to Codex, and why not. */
fun botsOnCodexLine(b: BotsOnCodex): String =
    if (b.runs) "Its Bots start on Codex too while Claude is full."
    else "Its Bots stay on Claude" + (b.why?.let { ": $it." } ?: ".")
