package tech.xdge.muxa.app.next

import tech.xdge.muxa.v2.InboxItem
import tech.xdge.muxa.v2.ItemKind
import tech.xdge.muxa.v2.ProjectSpec
import tech.xdge.muxa.v2.Terminal
import tech.xdge.muxa.v2.WorkThread

/** What a Thread waits for (ADR 0127): the user, an agent, or nothing. */
fun workState(thread: WorkThread, inbox: List<InboxItem>, groups: TerminalGroups): TaskState {
    if (thread.done) return TaskState.DONE
    val states = thread.openStates(groups)
    return when {
        thread.items(inbox).isNotEmpty() || thread.plan?.answer != null || TaskState.NEEDS_YOU in states -> TaskState.NEEDS_YOU
        TaskState.WORKING in states -> TaskState.WORKING
        states.isNotEmpty() && states.all { it == TaskState.PAUSED } -> TaskState.PAUSED
        else -> TaskState.IDLE
    }
}

/** Why the Thread waits for the user, in words. */
fun waitReason(thread: WorkThread, inbox: List<InboxItem>, groups: TerminalGroups): String {
    val kinds = thread.items(inbox).map { it.kind }
    val asks = TaskState.NEEDS_YOU in thread.openStates(groups) || ItemKind.DECIDE in kinds || ItemKind.REPLY in kinds
    return when {
        ItemKind.FAILED in kinds -> "Something failed"
        thread.plan?.state == "proposed" -> "A plan waits for your approval"
        asks || thread.plan?.answer != null -> "Asks you a question"
        ItemKind.REVIEW in kinds -> "Ready for your review"
        else -> "Needs you"
    }
}

/** The Thread's Tasks that work while something else in it waits for the user. */
fun workingBeside(thread: WorkThread, groups: TerminalGroups): String? = when (val n = thread.openStates(groups).count { it == TaskState.WORKING }) {
    0 -> null
    1 -> "1 Task working"
    else -> "$n Tasks working"
}

/** What waits for the user in a Thread. Each thing is here once. */
data class ThreadWaits(
    val items: List<InboxItem> = emptyList(),
    /** Agents that ask, without a Blocked item that shows it. */
    val agents: List<Terminal> = emptyList(),
    /** The plan waits and no item answers it. */
    val plan: Boolean = false,
) {
    val count: Int get() = items.size + agents.size + (if (plan) 1 else 0)
}

/** What the user can act on in the Thread; empty exactly when [workState] is not Needs you. */
fun waits(thread: WorkThread, inbox: List<InboxItem>, groups: TerminalGroups): ThreadWaits {
    if (thread.done) return ThreadWaits()
    val items = thread.items(inbox)
    val asked = items.filter { it.waiting }.mapNotNull { it.terminal }.toSet()
    val ids = thread.openTasks()
    return ThreadWaits(
        items,
        groups.tasks.filter { it.id in ids && it.id !in asked && groups.stateOf(it) == TaskState.NEEDS_YOU },
        thread.plan?.answer != null && items.none { it.kind == ItemKind.DECIDE && it.thread == thread.id },
    )
}

private fun WorkThread.openTasks(): Set<String> = tasks.filterNot { it.closed }.map { it.terminal }.toSet()

private fun WorkThread.openStates(groups: TerminalGroups): List<TaskState> {
    val ids = openTasks()
    return groups.tasks.filter { it.id in ids }.map(groups::stateOf)
}

private fun WorkThread.items(inbox: List<InboxItem>): List<InboxItem> {
    val ids = openTasks()
    return inbox.filter { it.thread == id || it.terminal in ids }
}

/** A Project of a Workspace, or that Workspace's work without one (ADR 0128). */
data class ProjectPlace(val at: WorkspaceBotPlace, val project: String?) {
    /** Names it in test tags. */
    val tag: String get() = project ?: "none.${at.workspace}"
}

/** A Project as the list shows it, with its open Threads. [spec] is null for work without a Project, and for a Project that was removed. */
data class ProjectGroup(val place: ProjectPlace, val spec: ProjectSpec?, val threads: List<WorkThread>) {
    companion object {
        /**
         * In the order of [specs], the work without a Project last. That is left out while it has no
         * Threads, unless the Workspace has no Projects: then it is the only way in. [needsWithout]
         * is for its Done Threads and for a talk about no Project.
         */
        fun of(
            at: WorkspaceBotPlace,
            specs: List<ProjectSpec>,
            open: List<WorkThread>,
            needsWithout: Boolean,
            stateOf: (WorkThread) -> TaskState,
        ): List<ProjectGroup> {
            val byProject = open.groupBy { it.project }
            fun group(name: String?, spec: ProjectSpec?) = ProjectGroup(ProjectPlace(at, name), spec, urgentFirst(byProject[name].orEmpty(), stateOf))
            // A Thread keeps the name of a Project that was removed.
            val removed = byProject.keys.filterNotNull().filter { name -> specs.none { it.name == name } }.sorted()
            val named = specs.map { group(it.name, it) } + removed.map { group(it, null) }
            return if (named.isEmpty() || needsWithout || null in byProject) named + group(null, null) else named
        }

        private val ORDER = listOf(TaskState.NEEDS_YOU, TaskState.WORKING, TaskState.IDLE, TaskState.PAUSED)

        /** The order inside each state is kept: the newest first. */
        fun urgentFirst(threads: List<WorkThread>, stateOf: (WorkThread) -> TaskState): List<WorkThread> =
            threads.sortedBy { ORDER.indexOf(stateOf(it)) }
    }
}

/** Every Workspace the Projects place can show, in each host's order. */
val NextModel.workPlaces: List<WorkspaceBotPlace>
    get() = connections.list.filter { it.sameAs == null }.flatMap { c -> c.workspaceList.map { WorkspaceBotPlace(c.key, it.name) } }

fun NextModel.titleOf(p: WorkspaceBotPlace): String =
    if (several) "${p.workspace} · ${hostTitle(p.host)}" else p.workspace

fun NextModel.hostTitle(host: String): String = connections.connection(host)?.title ?: host

fun NextModel.projectSpecs(at: WorkspaceBotPlace): List<ProjectSpec> =
    connections.connection(at.host)?.workspaceList?.firstOrNull { it.name == at.workspace }?.projects.orEmpty()

/** Work without a Project is named after its Workspace while that has no Projects. */
fun NextModel.titleOf(p: ProjectPlace): String =
    p.project ?: if (projectSpecs(p.at).isEmpty()) p.at.workspace else "Without a Project"

/** The Projects of every Workspace, then the work without one (ADR 0128). */
fun NextModel.projectGroups(stateOf: (WorkThread) -> TaskState): List<ProjectGroup> {
    val all = workPlaces.flatMap { at ->
        ProjectGroup.of(at, projectSpecs(at), openThreads(at), needsWithout(ProjectPlace(at, null)), stateOf)
    }
    val (named, without) = all.partition { it.place.project != null }
    return named + without
}

private fun NextModel.needsWithout(p: ProjectPlace): Boolean = doneThreads(p).isNotEmpty() || talkAt(p) != null

fun NextModel.openThreads(p: ProjectPlace, stateOf: (WorkThread) -> TaskState): List<WorkThread> =
    ProjectGroup.urgentFirst(openThreads(p.at).filter { it.project == p.project }, stateOf)

fun NextModel.doneThreads(p: ProjectPlace): List<WorkThread> {
    val c = connections.connection(p.at.host) ?: return emptyList()
    return c.threads.filter { it.done && it.workspace == p.at.workspace && it.project == p.project }.map { it.qualified(c) }
}

/** Tasks Projects cannot show in a Thread: an older host has none, and a Thread may lack a Workspace. */
fun NextModel.tasksOutsideWork(groups: TerminalGroups): List<Terminal> {
    val places = workPlaces.toSet()
    return groups.tasks.filter { t ->
        val thread = threadOf(t.id)?.takeUnless { it.done }
        val workspace = thread?.workspace
        val host = hostOf(t.id)?.key
        workspace == null || host == null || WorkspaceBotPlace(host, workspace) !in places
    }
}
