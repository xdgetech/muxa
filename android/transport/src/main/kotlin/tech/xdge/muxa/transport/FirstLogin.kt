package tech.xdge.muxa.transport

import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import net.schmizz.sshj.SSHClient
import java.io.IOException
import java.io.InputStream
import java.util.concurrent.TimeUnit

/**
 * The first connection's password logins (ADR 0109): find the bridge and check the
 * host before the key is added, or install muxa. Each call logs in once; the
 * password is never stored. Only fixed scripts run.
 */
object FirstLogin {
    /**
     * What the probe found: the bridge's absolute path, or null when muxa is not
     * installed, and `doctor --json` (empty from a bridge without it).
     */
    data class Probe(val bridge: String?, val report: String = "")

    /** The install line of the README, run by "Install for me". */
    const val INSTALL_LINE = "curl -fsSL https://github.com/xdgetech/muxa/releases/latest/download/install.sh | sh"

    private const val MARK = "muxa-bridge="
    private const val MAX_PROBE = 256 * 1024
    private const val MAX_INSTALL_TAIL = 16 * 1024
    private const val PROBE_WAIT_S = 60L

    /**
     * An SSH exec runs a non-login shell, whose `PATH` often lacks Homebrew and
     * `~/.local/bin`: the login shell's `PATH` comes first, then the usual folders and the Mac app's copy.
     * The doctor runs with that `PATH` too. The same script as MuxaKit's.
     */
    internal val PROBE_SCRIPT = """
        lp=$("${'$'}{SHELL:-/bin/sh}" -lc 'printf "\n%s\n" "${'$'}PATH"' </dev/null 2>/dev/null | tail -n 1)
        [ -z "${'$'}lp" ] || PATH="${'$'}lp:${'$'}PATH"
        export PATH
        for c in "$(command -v muxa-bridge 2>/dev/null)" "${'$'}HOME/.local/bin/muxa-bridge" /opt/homebrew/bin/muxa-bridge /usr/local/bin/muxa-bridge /Applications/Muxa.app/Contents/Helpers/muxa-bridge; do
          case "${'$'}c" in /*) if [ -x "${'$'}c" ]; then printf '$MARK%s\n' "${'$'}c"; "${'$'}c" doctor --json 2>/dev/null; exit 0; fi ;; esac
        done
        printf '$MARK\n'
    """.trimIndent()

    /** The probe's output: the mark line, then the doctor's JSON. */
    internal fun parse(output: String): Probe {
        val lines = output.split("\n")
        val at = lines.indexOfFirst { it.startsWith(MARK) }
        if (at < 0) throw TransportError.Failed("the host did not answer the check")
        val path = lines[at].removePrefix(MARK)
        if (path.isEmpty()) return Probe(null)
        return Probe(path, lines.drop(at + 1).joinToString("\n"))
    }

    /** A path a restricted key's `command=` runs as typed: absolute, and no character the shell would split or expand. */
    fun isPlainPath(path: String): Boolean =
        path.startsWith("/") && path.all { it.code < 128 && (it.isLetterOrDigit() || it in "/._+-") }

    /** Logs in with [password] and finds the bridge. */
    suspend fun probe(target: SshTarget, password: String): Probe = withLogin(target, password) { client ->
        val output = try {
            client.startSession().use { session ->
                val cmd = session.exec(PROBE_SCRIPT)
                val text = readAtMost(cmd.inputStream, MAX_PROBE).toString(Charsets.UTF_8)
                cmd.join(PROBE_WAIT_S, TimeUnit.SECONDS)
                text
            }
        } catch (e: IOException) {
            throw TransportError.Failed("could not check ${target.host}: ${e.message}")
        }
        parse(output)
    }

    /** Logs in with [password] and runs [INSTALL_LINE]. Returns the end of its output. */
    suspend fun install(target: SshTarget, password: String): String = withLogin(target, password) { client ->
        try {
            client.startSession().use { session ->
                val cmd = session.exec(INSTALL_LINE)
                // stderr goes to the same tail: curl and the script report there.
                val err = StringBuilder()
                val reader = Thread { err.append(cmd.errorStream.readBytes().toString(Charsets.UTF_8)) }
                    .apply { isDaemon = true; start() }
                val out = cmd.inputStream.readBytes().toString(Charsets.UTF_8)
                cmd.join()
                reader.join()
                val tail = (out + err).takeLast(MAX_INSTALL_TAIL)
                val code = cmd.exitStatus ?: -1
                if (code != 0) throw TransportError.InstallFailed(code, tail)
                tail
            }
        } catch (e: IOException) {
            throw TransportError.Failed("the install on ${target.host} stopped: ${e.message}")
        }
    }

    /** Runs [body] in one password login, then closes it. The host key must already be pinned. */
    internal suspend fun <T> withLogin(target: SshTarget, password: String, body: (SSHClient) -> T): T =
        withContext(Dispatchers.IO) {
            val client = SshLogin.login(target) { it.authPassword(target.user, password) }
            try {
                body(client)
            } finally {
                runCatching { client.disconnect() }
            }
        }

    // `InputStream.readNBytes` needs API 33; the app runs from API 28.
    internal fun readAtMost(input: InputStream, max: Int): ByteArray {
        val buf = ByteArray(max)
        var n = 0
        while (n < max) {
            val read = input.read(buf, n, max - n)
            if (read < 0) break
            n += read
        }
        return buf.copyOf(n)
    }
}
