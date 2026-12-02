package tech.xdge.muxa.session

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import tech.xdge.muxa.transport.HostKey
import tech.xdge.muxa.transport.SshTarget

class HostStoreTest {
    @get:Rule
    val dir = TemporaryFolder()

    @Test
    fun savedHostsSurviveAReload() {
        val file = dir.root.resolve("hosts.json")
        val store = HostStore(file)
        val a = Host(name = "mini", target = SshTarget(host = "mini.example", user = "me"))
        val b = Host(name = "", target = SshTarget(host = "box.example", port = 2222, user = "dev"))
        store.upsert(a)
        store.upsert(b)
        store.setConnect(b.id, true)
        store.move(1, 0)
        val edited = a.copy(
            target = a.target.copy(hostKey = HostKey.parse("ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAICmVLvUbABi5WZoMHwkY/jy0DxNDGNMw2TRDgtxMPf9x")),
        )
        store.upsert(edited)

        val again = HostStore(file)
        val c = again.contents.value
        assertEquals(listOf(b.copy(connect = true), edited), c.hosts)
        assertEquals(listOf(b.id), c.connected.map { it.id })
        assertEquals("box.example", c.hosts[0].title)
        assertNull(again.storageError.value)

        again.delete(b.id)
        assertEquals(listOf(edited), HostStore(file).contents.value.hosts)
        assertEquals(emptyList<Host>(), again.contents.value.connected)
    }

    @Test
    fun theMarkIsTheNameCutUnlessTheUserSetOne() {
        val target = SshTarget(host = "build-server.example", user = "me")
        assertEquals("build-se", Host(name = "", target = target).markText)
        assertEquals("mini", Host(name = "mini", target = target).markText)
        assertEquals("studio-m", Host(name = "studio-mac", target = target).markText)
        assertEquals("ci", Host(name = "studio-mac", target = target, mark = "ci").markText)
        assertEquals("studio-m", Host(name = "studio-mac", target = target, mark = " ").markText)
    }

    @Test
    fun theHostLastUsedBecomesAConnectedHost() {
        val file = dir.root.resolve("hosts.json")
        file.writeText(
            """{"hosts":[{"id":"h1","name":"mini","target":{"host":"mini.example","user":"me"}},""" +
                """{"id":"h2","name":"studio","target":{"host":"studio.example","user":"me"}}],"lastUsed":"h2"}""",
        )
        val store = HostStore(file)
        assertEquals(listOf(false, true), store.contents.value.hosts.map { it.connect })
        assertNull(store.contents.value.lastUsed)
        // Saved at once, so the next start reads the flag.
        assertEquals(listOf("h2"), HostStore(file).contents.value.connected.map { it.id })
        assertTrue("lastUsed" !in file.readText())
    }

    @Test
    fun aFileFromAnOlderVersionStillLoads() {
        val file = dir.root.resolve("hosts.json")
        file.writeText(
            """{"hosts":[{"id":"h1","name":"mini","target":{"host":"mini.example","user":"me"}}],""" +
                """"lastUsed":"h1","lastPanes":{"h1":{"session":"work","pane":"%3"}}}""",
        )
        val store = HostStore(file)
        assertEquals(listOf("h1"), store.contents.value.hosts.map { it.id })
        assertEquals(listOf("h1"), store.contents.value.connected.map { it.id })
        assertNull(store.storageError.value)
    }

    @Test
    fun aDamagedFileIsReportedNotOverwritten() {
        val file = dir.root.resolve("hosts.json")
        file.writeText("not json")
        val store = HostStore(file)
        assertTrue(store.contents.value.hosts.isEmpty())
        assertNotNull(store.storageError.value)
        assertEquals("not json", file.readText())
    }
}
