package tech.xdge.muxa.app.next

import tech.xdge.muxa.v2.Paused
import tech.xdge.muxa.v2.TaskOrder
import tech.xdge.muxa.v2.Terminal

/**
 * The live terminals as the Tasks lists show them: muxa's Tasks, then the paused
 * Tasks (ADR 0104), and the other terminals apart. Any other terminal that is not
 * live is left out; a failed agent already has a Failed Inbox item.
 */
data class TerminalGroups(val tasks: List<Terminal>, val others: List<Terminal>, val paused: Set<String> = emptySet()) {
    val isEmpty: Boolean get() = tasks.isEmpty() && others.isEmpty()

    /** Paused is muxa's state of the Task, not one its agent reports. */
    fun stateOf(t: Terminal): TaskState = if (t.id in paused) TaskState.PAUSED else t.state

    fun needsYou(t: Terminal): Boolean = stateOf(t) == TaskState.NEEDS_YOU

    /** The Tasks as Needs you, Recent and the rest at [nowMs] (ADR 0106). */
    fun parts(nowMs: Long): TaskOrder.Parts = TaskOrder.parts(tasks, nowMs, ::needsYou)

    /**
     * The Tasks by Workspace, the newest state change first; null for Tasks without one. A Task
     * that needs the user is listed once, on top, so it is left out here; its Workspace stays.
     */
    val byWorkspace: Map<String?, List<Terminal>>
        get() = tasks.groupBy { it.workspace }.mapValues { (_, list) -> TaskOrder.newestFirst(list.filterNot(::needsYou)) }

    companion object {
        fun of(terminals: List<Terminal>, paused: List<Paused> = emptyList()): TerminalGroups {
            // A Task's shells are listed with their Task, never on their own; a Bot's talks, runs
            // and members stay on its page (ADR 0086).
            val live = terminals.filter { it.live && !it.isTaskShell && !it.belongsToBot }
            val (tasks, others) = live.partition { it.isTask }
            val stopped = paused.map { it.terminal }.filter { p -> p.isTask && !p.belongsToBot && tasks.none { it.id == p.id } }
            return TerminalGroups(tasks + stopped, others, stopped.map { it.id }.toSet())
        }
    }
}

/** The live shells of the Task whose agent is [agent] (ADR 0079), in the server's order. */
fun List<Terminal>.shellsOf(agent: Terminal): List<Terminal> {
    val dir = agent.taskDir ?: return emptyList()
    if (!agent.isTaskAgent) return emptyList()
    return filter { it.live && it.isTaskShell && it.taskDir == dir }
}

/**
 * A terminal muxa started for a Task. A Routine run also carries `muxa.dir`,
 * so the kind decides: Routine runs never mix with Tasks.
 */
val Terminal.isTask: Boolean get() = labels["muxa.kind"] == TASK_KIND && taskDir != null

/** What a terminal is called in lists: a Task's title, branch or name, a Routine run's Routine, else its id. */
val Terminal.title: String
    get() = taskTitle?.ifEmpty { null } ?: branch ?: name ?: labels["muxa.routine"]?.let { "Routine $it" } ?: "Terminal $id"

private const val TASK_KIND = "task"
