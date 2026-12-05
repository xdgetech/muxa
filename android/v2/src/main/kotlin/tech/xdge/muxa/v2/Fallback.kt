package tech.xdge.muxa.v2

/** The fallback login and the earliest primary login reset, in Unix seconds. */
data class AgentFallback(val login: String, val primaryFullUntil: Long, val target: AgentKind) {
    val primary: AgentKind get() = target.other
}

/** Whether a new Task would fall back under the Workspace’s subscription settings. */
fun Settings.agentFallback(workspace: String, usage: List<SubscriptionUsage>, nowSeconds: Long): AgentFallback? {
    val ws = workspaces.firstOrNull { it.name == workspace } ?: return null
    val target = AgentKind.entries.firstOrNull { it.id == ws.agent.fallback } ?: return null
    fun ofKind(agent: AgentKind): List<String> {
        val names = ws.subscriptions.filter { n -> subscriptions.any { it.name == n && it.agent == agent.id } }
        return if (ws.switchSubscriptions) names else names.take(1)
    }
    fun fullUntil(name: String) = usage.firstOrNull { it.name == name }?.fullUntil(nowSeconds)
    val primary = ofKind(target.other)
    val resets = primary.mapNotNull(::fullUntil)
    val until = resets.minOrNull() ?: return null
    if (resets.size != primary.size) return null
    val login = ofKind(target).firstOrNull { fullUntil(it) == null } ?: return null
    return AgentFallback(login, until, target)
}
