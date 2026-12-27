package tech.xdge.muxa.app.next

import kotlinx.coroutines.launch
import tech.xdge.muxa.v2.InboxItem
import tech.xdge.muxa.v2.ItemKind
import tech.xdge.muxa.v2.ProjectSpec
import tech.xdge.muxa.v2.Terminal
import tech.xdge.muxa.v2.ThreadEntry
import tech.xdge.muxa.v2.V2Client
import tech.xdge.muxa.v2.WorkThread

/** The Thread of the Task whose agent is, or was, [terminal]. Ids are qualified by the host, as terminal ids are. */
fun NextModel.threadOf(terminal: String): WorkThread? {
    val (c, raw) = connections.route(terminal) ?: return null
    return c.threads.firstOrNull { th -> th.tasks.any { it.terminal == raw } }?.qualified(c)
}

fun NextModel.threadById(id: String): WorkThread? {
    val (c, raw) = connections.route(id) ?: return null
    return c.threads.firstOrNull { it.id == raw }?.qualified(c)
}

/** Goes up when a Thread of the host of [id] changes, its log too. */
fun NextModel.threadsChanged(id: String): Int = connections.route(id)?.first?.threadsChanged ?: 0

/** The Thread's log, the oldest first; null when the host refused, with the error shown. */
suspend fun NextModel.threadLog(id: String): List<ThreadEntry>? {
    val (c, raw) = connections.route(id) ?: return null
    var log: List<ThreadEntry>? = null
    request(c) { _, client -> log = client.thread(raw).log.map { e -> e.copy(terminal = e.terminal?.let(c::qualify)) } }
    return log
}

/** Done closes the Thread's Tasks (ADR 0131); the server's message when that would lose work and [force] was not given. */
suspend fun NextModel.setThread(id: String, done: Boolean, force: Boolean): String? {
    val (c, raw) = connections.route(id) ?: return null
    return orLoss(c) { it.setThread(raw, done, force) }
}

/** The Projects a Thread can move to: those of its Workspace. */
fun NextModel.projectsFor(thread: WorkThread): List<ProjectSpec> =
    connections.route(thread.id)?.first?.workspaceList?.firstOrNull { it.name == thread.workspace }?.projects.orEmpty()

fun NextModel.moveThread(id: String, project: String?) {
    val (c, raw) = connections.route(id) ?: return
    scope.launch { request(c) { _, client -> client.moveThread(raw, project) } }
}

internal fun WorkThread.qualified(c: HostConnection): WorkThread =
    copy(
        id = c.qualify(id),
        tasks = tasks.map { it.copy(terminal = c.qualify(it.terminal)) },
        plan = plan?.let { p -> p.copy(steps = p.steps.map { it.copy(terminal = it.terminal?.let(c::qualify)) }) },
    )

/** The Thread of an [item] whose plan waits for the user (ADR 0125). */
fun NextModel.planToAnswer(item: InboxItem): WorkThread? =
    item.thread?.takeIf { item.kind == ItemKind.DECIDE }?.let(::threadById)?.takeIf { it.plan?.answer != null }

/** Approves the plan as [thread] shows it, or lets one that asks go on; false when the host refused. */
suspend fun NextModel.approvePlan(thread: WorkThread): Boolean {
    val revision = thread.plan?.revision ?: return false
    return onPlan(thread.id) { client, raw -> client.approvePlan(raw, revision) }
}

suspend fun NextModel.stopPlan(id: String): Boolean = onPlan(id) { client, raw -> client.stopPlan(raw) }

private suspend fun NextModel.onPlan(id: String, body: suspend (V2Client, String) -> Unit): Boolean {
    val (c, raw) = connections.route(id) ?: return false.also { requestError = "Not connected." }
    var ok = false
    request(c) { _, client ->
        body(client, raw)
        ok = true
    }
    return ok
}
