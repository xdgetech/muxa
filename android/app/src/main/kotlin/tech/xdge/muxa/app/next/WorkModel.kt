package tech.xdge.muxa.app.next

import tech.xdge.muxa.v2.InboxItem
import tech.xdge.muxa.v2.Terminal
import tech.xdge.muxa.v2.WorkThread

/** What a Thread waits for (ADR 0127): the user, an agent, or nothing. */
fun workState(thread: WorkThread, inbox: List<InboxItem>, groups: TerminalGroups): TaskState {
    if (thread.done) return TaskState.DONE
    val ids = thread.tasks.filterNot { it.closed }.map { it.terminal }.toSet()
    val states = groups.tasks.filter { it.id in ids }.map(groups::stateOf)
    val asks = inbox.any { it.thread == thread.id || it.terminal in ids }
    return when {
        asks || thread.plan?.answer != null || TaskState.NEEDS_YOU in states -> TaskState.NEEDS_YOU
        TaskState.WORKING in states -> TaskState.WORKING
        states.isNotEmpty() && states.all { it == TaskState.PAUSED } -> TaskState.PAUSED
        else -> TaskState.IDLE
    }
}

/** The Threads of one Project, or of none, as Work lists them. */
data class WorkGroup(val project: String?, val threads: List<WorkThread>) {
    companion object {
        private val ORDER = listOf(TaskState.NEEDS_YOU, TaskState.WORKING, TaskState.IDLE, TaskState.PAUSED)

        /** In the order of [projects], those without one last; in a group what waits for the user is first. */
        fun of(threads: List<WorkThread>, projects: List<String>, stateOf: (WorkThread) -> TaskState): List<WorkGroup> {
            val groups = threads.groupBy { it.project }
            // A Thread keeps the name of a Project that was removed.
            val removed = groups.keys.filterNotNull().filterNot { it in projects }.sorted()
            return (projects + removed + null).mapNotNull { name ->
                groups[name]?.let { list -> WorkGroup(name, list.sortedBy { ORDER.indexOf(stateOf(it)) }) }
            }
        }
    }
}

/** Every Workspace Work can show, in each host's order. */
val NextModel.workPlaces: List<WorkspaceBotPlace>
    get() = connections.list.filter { it.sameAs == null }.flatMap { c -> c.workspaceList.map { WorkspaceBotPlace(c.key, it.name) } }

fun NextModel.titleOf(p: WorkspaceBotPlace): String =
    if (several) "${p.workspace} · ${connections.connection(p.host)?.title ?: p.host}" else p.workspace

fun NextModel.workGroups(place: WorkspaceBotPlace, stateOf: (WorkThread) -> TaskState): List<WorkGroup> {
    val workspace = connections.connection(place.host)?.workspaceList?.firstOrNull { it.name == place.workspace }
    return WorkGroup.of(openThreads(place), workspace?.projects.orEmpty().map { it.name }, stateOf)
}

fun NextModel.doneThreads(place: WorkspaceBotPlace): List<WorkThread> {
    val c = connections.connection(place.host) ?: return emptyList()
    return c.threads.filter { it.done && it.workspace == place.workspace }.map { it.qualified(c) }
}

/** Tasks Work cannot show in a Thread: an older host has none, and a Thread may lack a Workspace. */
fun NextModel.tasksOutsideWork(groups: TerminalGroups): List<Terminal> {
    val places = workPlaces.toSet()
    return groups.tasks.filter { t ->
        val thread = threadOf(t.id)?.takeUnless { it.done }
        val workspace = thread?.workspace
        val host = hostOf(t.id)?.key
        workspace == null || host == null || WorkspaceBotPlace(host, workspace) !in places
    }
}
