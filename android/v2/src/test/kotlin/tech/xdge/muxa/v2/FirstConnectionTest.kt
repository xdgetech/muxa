package tech.xdge.muxa.v2

import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.channels.ReceiveChannel
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.fail
import org.junit.Test
import tech.xdge.muxa.transport.ByteChannel
import tech.xdge.muxa.transport.TransportError

/** What a first connection needs from `:v2` (ADR 0109). */
class FirstConnectionTest {
    /** A channel that ends before any frame: with [error], or cleanly. */
    private class Failing(private val error: Exception?) : ByteChannel {
        private val out = Channel<ByteArray>(Channel.UNLIMITED)
        override val bytes: ReceiveChannel<ByteArray> = out

        override suspend fun send(data: ByteArray) {
            out.close(error)
        }

        override suspend fun close() {
            out.close()
        }
    }

    @Test
    fun aTransportErrorBeforeTheWelcomeReachesOpenAsItself() = runBlocking {
        try {
            V2Client.open(Failing(TransportError.BridgeMissing()), "test")
            fail("opened")
        } catch (_: TransportError.BridgeMissing) {
        }
        try {
            V2Client.open(Failing(null), "test")
            fail("opened")
        } catch (e: V2Error.Lost) {
            assertEquals("the connection closed", e.message)
        }
    }

    @Test
    fun theDoctorsJsonIsAHostCheckAndAnythingElseIsNot() {
        val text = """
            {"checks":[{"id":"daemon","state":"fail","title":"muxa is not running","detail":"",
                        "fix":{"text":"Start it, and at every login.","command":"muxa-bridge daemon install"}}],
             "suggested_roots":[{"path":"~/Projects","repos":3}]}
        """.trimIndent()
        val check = HostCheck.decode(text)!!
        assertEquals(listOf("daemon"), check.open.map { it.id })
        assertEquals(listOf(SuggestedRoot("~/Projects", 3)), check.suggestedRoots)
        assertNull(HostCheck.decode(""))
        assertNull(HostCheck.decode("error: unknown command doctor"))
    }
}
