package tech.xdge.muxa.transport

import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.io.File

class FirstLoginTest {
    @get:Rule val dir = TemporaryFolder()

    @Test
    fun theProbeOutputGivesThePathAndTheReport() {
        val found = FirstLogin.parse("Welcome!\nmuxa-bridge=/opt/homebrew/bin/muxa-bridge\n{\"checks\":[]}\n")
        assertEquals("/opt/homebrew/bin/muxa-bridge", found.bridge)
        assertEquals("{\"checks\":[]}\n", found.report)
        assertEquals(FirstLogin.Probe(null), FirstLogin.parse("muxa-bridge=\n"))
        try {
            FirstLogin.parse("sh: syntax error\n")
            fail("no mark")
        } catch (_: TransportError.Failed) {
        }
    }

    @Test
    fun onlyAPlainAbsolutePathGoesIntoTheKey() {
        assertTrue(FirstLogin.isPlainPath("/Users/me/.local/bin/muxa-bridge"))
        assertTrue(FirstLogin.isPlainPath("/opt/homebrew/bin/muxa-bridge"))
        assertFalse(FirstLogin.isPlainPath("~/.local/bin/muxa-bridge"))
        assertFalse(FirstLogin.isPlainPath("/Users/my name/bin/muxa-bridge"))
        assertFalse(FirstLogin.isPlainPath("/x/$(id)/muxa-bridge"))
        assertFalse(FirstLogin.isPlainPath("/x/müxa"))
    }

    @Test
    fun aMissingBridgeEndsTheBytesWithItsOwnError() = runBlocking {
        val channel = StreamBytes(ByteArrayInputStream(ByteArray(0)), ByteArrayOutputStream(), {}) {
            TransportError.BridgeMissing()
        }
        try {
            for (chunk in channel.bytes) fail("no bytes")
            fail("no error")
        } catch (_: TransportError.BridgeMissing) {
        }
    }

    /** Runs the probe as sshd would, in a fresh HOME whose login shell adds `tools`. */
    private fun probe(home: File, shell: String): FirstLogin.Probe {
        val p = ProcessBuilder("/bin/sh", "-c", FirstLogin.PROBE_SCRIPT).apply {
            environment().clear()
            environment()["HOME"] = home.path
            environment()["PATH"] = "/usr/bin:/bin"
            environment()["SHELL"] = shell
        }.start()
        val out = p.inputStream.readBytes().toString(Charsets.UTF_8)
        assertEquals(0, p.waitFor())
        return FirstLogin.parse(out)
    }

    private fun script(file: File, body: String) {
        file.parentFile.mkdirs()
        file.writeText("#!/bin/sh\n$body\n")
        file.setExecutable(true)
    }

    @Test
    fun theProbeFindsTheBridgeOnTheLoginPathAndRunsTheDoctor() {
        val home = dir.newFolder()
        val tools = home.resolve("tools")
        val shell = home.resolve("login-sh")
        script(shell, "echo 'Last login: today'\nPATH=${tools.path}:\$PATH; export PATH\nshift; eval \"\$1\"")

        assertEquals(FirstLogin.Probe(null), probe(home, shell.path))

        script(tools.resolve("muxa-bridge"), "[ \"\$1 \$2\" = 'doctor --json' ] && command -v hc && echo '{\"checks\":[]}'")
        script(tools.resolve("hc"), "")
        val found = probe(home, shell.path)
        assertEquals(tools.resolve("muxa-bridge").path, found.bridge)
        assertEquals("the doctor sees the login PATH", tools.resolve("hc").path + "\n{\"checks\":[]}\n", found.report)
    }

    @Test
    fun theProbeFallsBackToTheUsualFolders() {
        val home = dir.newFolder()
        val bridge = home.resolve(".local/bin/muxa-bridge")
        script(bridge, "")
        assertEquals(bridge.path, probe(home, "/nonexistent/sh").bridge)
        assertNull(probe(dir.newFolder(), "/nonexistent/sh").bridge)
    }
}
