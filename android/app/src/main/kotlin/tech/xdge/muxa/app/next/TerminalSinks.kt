package tech.xdge.muxa.app.next

import tech.xdge.muxa.v2.V2Event

/**
 * Where each channel's events go. The host sends a terminal's screen right after the attach reply,
 * so it can arrive before the attach that asked for it has its sink: those events wait here.
 */
class TerminalSinks {
    private val sinks = mutableMapOf<Int, (V2Event) -> Unit>()
    private val early = mutableMapOf<Int, MutableList<V2Event>>()
    private var attaching = 0

    /** Runs [attach], which returns the channel, then gives [sinkOf] its events from the first one on. */
    suspend fun attach(attach: suspend () -> Int, sinkOf: (Int) -> (V2Event) -> Unit): Int {
        attaching++
        try {
            val channel = attach()
            val sink = sinkOf(channel)
            sinks[channel] = sink
            early.remove(channel)?.forEach(sink)
            return channel
        } finally {
            attaching--
            // What is left belongs to channels nobody waits for.
            if (attaching == 0) early.clear()
        }
    }

    fun send(channel: Int, event: V2Event) {
        val sink = sinks[channel]
        when {
            sink != null -> sink(event)
            attaching > 0 -> early.getOrPut(channel) { mutableListOf() }.add(event)
        }
    }

    fun remove(channel: Int) {
        sinks.remove(channel)
    }
}
