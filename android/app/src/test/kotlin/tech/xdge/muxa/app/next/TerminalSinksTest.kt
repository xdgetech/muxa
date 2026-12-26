package tech.xdge.muxa.app.next

import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Test
import tech.xdge.muxa.v2.V2Event

class TerminalSinksTest {
    private val got = mutableListOf<V2Event>()

    @Test
    fun eventsBeforeTheAttachReturnsReachItsSinkInOrder() = runBlocking {
        val sinks = TerminalSinks()
        val events = listOf(V2Event.Paint(3), V2Event.Output(3, "a".toByteArray()), V2Event.Output(3, "b".toByteArray()))
        sinks.attach({
            sinks.send(3, events[0])
            sinks.send(3, events[1])
            3
        }) { got::add }
        sinks.send(3, events[2])
        assertEquals(events, got)
    }

    @Test
    fun eventsOfAChannelNobodyWaitsForAreDropped() = runBlocking {
        val sinks = TerminalSinks()
        sinks.send(3, V2Event.Paint(3))
        sinks.attach({ 4.also { sinks.send(3, V2Event.Paint(3)) } }) { got::add }
        sinks.attach({ 3 }) { got::add }
        assertEquals(emptyList<V2Event>(), got)
    }

    @Test
    fun aRemovedSinkGetsNothingMore() = runBlocking {
        val sinks = TerminalSinks()
        sinks.attach({ 3 }) { got::add }
        sinks.remove(3)
        sinks.send(3, V2Event.Paint(3))
        assertEquals(emptyList<V2Event>(), got)
    }
}
