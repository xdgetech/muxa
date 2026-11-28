package tech.xdge.muxa.v2

/**
 * The order of every Task list (ADR 0106): Needs you, then Recent, then the rest, the newest
 * state change first. The Swift twin in MuxaV2 follows the same rules.
 */
object TaskOrder {
    /** How far back an opened Task stays in Recent. */
    const val RECENT_WINDOW_MS = 8 * 60 * 60 * 1000L

    /** At most this many Tasks in Recent. */
    const val RECENT_MAX = 5

    /** A Task list cut in its three parts; each Task is in exactly one. */
    data class Parts(val needsYou: List<Terminal>, val recent: List<Terminal>, val rest: List<Terminal>)

    /** The newest state change first; Tasks without a time after them, in the server's order. */
    fun newestFirst(tasks: List<Terminal>): List<Terminal> {
        val (timed, untimed) = tasks.partition { it.stateSinceMs != null }
        // sortedByDescending is stable, so equal times keep the server's order.
        return timed.sortedByDescending { it.stateSinceMs } + untimed
    }

    /** [tasks] in their parts at [nowMs]. Needs you takes a Task before Recent does. */
    fun parts(tasks: List<Terminal>, nowMs: Long, needsYou: (Terminal) -> Boolean): Parts {
        val (urgent, others) = tasks.partition(needsYou)
        val recent = others
            .filter { t -> t.openedMs?.let { nowMs - it <= RECENT_WINDOW_MS } == true }
            .sortedByDescending { it.openedMs }
            .take(RECENT_MAX)
        val recentIds = recent.map { it.id }.toSet()
        return Parts(newestFirst(urgent), recent, newestFirst(others.filter { it.id !in recentIds }))
    }
}
