package tech.xdge.muxa.app.next

import tech.xdge.muxa.v2.BotsOnCodex
import tech.xdge.muxa.v2.CodexFallback
import tech.xdge.muxa.v2.Settings
import tech.xdge.muxa.v2.SubscriptionUsage
import tech.xdge.muxa.v2.codexFallback

// The Codex fallback (ADR 0113, ADR 0114) as Start Task and Settings word it.

/**
 * Whether a new Task of [workspace] would start on Codex, as the host decides it. Claude in Chrome
 * keeps it on Claude. Null: it starts on Claude.
 */
fun Settings.taskFallback(workspace: String, usage: List<SubscriptionUsage>, chrome: Boolean, nowSeconds: Long): CodexFallback? =
    if (chrome) null else codexFallback(workspace, usage, nowSeconds)

/** `Codex · chatgpt 12% — Claude logins full until 14:00`. [time] formats Unix seconds. */
fun fallbackLine(f: CodexFallback, usage: List<SubscriptionUsage>, nowSeconds: Long, time: (Long) -> String): String {
    val window = usage.firstOrNull { it.name == f.login }?.windows?.firstOrNull()?.takeIf { !it.hasReset(nowSeconds) }
    val login = listOfNotNull(f.login, window?.let { "${it.usedPercent}%" }).joinToString(" ")
    return "Codex · $login — Claude logins full until ${time(f.claudeFullUntil)}"
}

/** Whether a Workspace's Bots follow it to Codex, and why not. */
fun botsOnCodexLine(b: BotsOnCodex): String =
    if (b.runs) "Its Bots start on Codex too while Claude is full."
    else "Its Bots stay on Claude" + (b.why?.let { ": $it." } ?: ".")
