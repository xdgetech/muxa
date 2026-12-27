package tech.xdge.muxa.v2

/** Which entries of a Thread's History stay out of sight until the user asks (ADR 0135). Swift has the same. */
object HistoryFold {
    /** The request that began the Thread. */
    private const val HEAD = 1
    private const val TAIL = 5

    /**
     * Null when everything shows. One entry alone is never hidden: the line that says so takes as
     * much room.
     */
    fun hidden(count: Int): IntRange? = if (count > HEAD + TAIL + 1) HEAD until count - TAIL else null
}
