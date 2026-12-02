package tech.xdge.muxa.app.next

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import tech.xdge.muxa.session.Host
import tech.xdge.muxa.transport.SshTarget

class HostDraftTest {
    @Test
    fun anEditKeepsTheConnectFlagAndSavesTheMark() {
        val old = Host("h1", "studio-mac", SshTarget("studio.example", 22, "me"), connect = true)
        val saved = HostDraft.of(old).copy(mark = "studio").host(old)
        assertTrue(saved.connect)
        assertEquals("studio", saved.mark)
        assertEquals("studio", saved.markText)
        // An empty mark falls back to the name, cut.
        val plain = HostDraft.of(old).copy(mark = "  ").host(old)
        assertNull(plain.mark)
        assertEquals("studio-m", plain.markText)
    }
}
