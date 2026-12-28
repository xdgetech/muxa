package tech.xdge.muxa.v2

import java.io.File
import java.io.IOException
import java.nio.file.Files
import java.util.Base64
import java.util.zip.ZipFile
import kotlin.coroutines.cancellation.CancellationException
import kotlinx.coroutines.async
import kotlinx.coroutines.cancel
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.supervisorScope
import kotlinx.coroutines.withTimeout
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.decodeFromJsonElement
import kotlinx.serialization.json.jsonObject
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test

/** Download All (ADR 0139). The names are the cases of Swift's fixture `output-zip.json`. */
class OutputZipTest {
    @Serializable
    private data class Case(
        val title: String,
        val tasks: List<ThreadTask>,
        val outputs: List<TaskOutputs>,
        val name: String,
        val inside: List<String>,
        val refused: List<String>,
    )

    @Test
    fun eachFileGetsASafePathOfItsOwn() {
        val text = javaClass.classLoader!!.getResource("output-zip.json")!!.readText()
        val cases = json.decodeFromJsonElement<List<Case>>(json.parseToJsonElement(text).jsonObject.getValue("cases"))
        assertEquals(4, cases.size)
        for (c in cases) {
            val zip = OutputZip(c.title, c.tasks, c.outputs)
            assertEquals(c.name, zip.name)
            assertEquals(c.inside, zip.entries.map { it.inside })
            assertEquals(c.refused, zip.refused.map { it.path })
        }
    }

    @Test
    fun theUnpackedFilesAreTheFilesOfTheHost() = inFolder { folder ->
        val png = ByteArray(300_000) { (it * 31 xor (it shr 7)).toByte() }
        val base64 = Base64.getEncoder()
        val texts = mapOf("docs/page.html" to "<img src=\"shots/a.png\">\r\n", "メモ.md" to "\uFEFF# 日本語 か\u3099\n", "empty.md" to "")
        val sjis = byteArrayOf(0x93.toByte(), 0xFA.toByte())
        val files = texts.mapValues { ReaderContent("", text = it.value, mtime = 1_798_000_000) } + mapOf(
            "docs/shots/a.png" to ReaderContent("", data = base64.encodeToString(png)),
            "sjis.html" to ReaderContent("", text = "\uFFFD", data = base64.encodeToString(sjis)),
        )
        val bytes = texts.mapValues { it.value.toByteArray() } + mapOf("docs/shots/a.png" to png, "sjis.html" to sjis)
        val file = File(folder, "out.zip")
        assertEquals(OutputZip.Written(5, emptyList()), zip(files.keys.toList()).write(file, { files.getValue(it.path) }))
        val saved = unzip(file)
        assertEquals(bytes.keys.map { "QA/$it" }.toSet(), saved.keys)
        for ((path, expected) in bytes) assertArrayEquals(path, expected, saved.getValue("QA/$path"))
    }

    @Test
    fun aFileThatCannotBeReadIsNamedAndTheOthersAreSaved() = inFolder { folder ->
        val file = File(folder, "out.zip")
        val steps = mutableListOf<Int>()
        val written = zip(listOf("a.md", "gone.png", "tool.bin", "../b.md", "c.md")).write(file, { entry ->
            when (entry.path) {
                "gone.png" -> throw IOException("no longer on the host")
                // As a host before ADR 0139 answers.
                "tool.bin" -> ReaderContent(entry.path, binary = true)
                else -> ReaderContent(entry.path, text = entry.path)
            }
        }) { steps += it }
        assertEquals(2, written.saved)
        assertEquals(listOf("../b.md", "gone.png", "tool.bin"), written.missing.map { it.path })
        assertEquals("no longer on the host", written.missing[1].reason)
        assertEquals(listOf(0, 1, 2, 3), steps)
        assertEquals(setOf("QA/a.md", "QA/c.md"), unzip(file).keys)
    }

    @Test
    fun nothingReadLeavesNoZip() = inFolder { folder ->
        val written = zip(listOf("a.md")).write(File(folder, "out.zip"), { throw IOException("gone") })
        assertEquals(0, written.saved)
        assertEquals(listOf("a.md"), written.missing.map { it.path })
        assertEquals(emptyList<String>(), folder.list()!!.toList())
    }

    /** Also when the read under way fails because of it. */
    @Test
    fun aStoppedDownloadLeavesNoFile() {
        for (readFails in listOf(true, false)) inFolder { folder ->
            var reads = 0
            supervisorScope {
                val work = async {
                    zip(listOf("a.md", "b.md", "c.md")).write(File(folder, "out.zip"), { entry ->
                        reads++
                        if (entry.path == "b.md") {
                            currentCoroutineContext().cancel()
                            if (readFails) throw IOException("gone")
                        }
                        ReaderContent(entry.path, text = "x")
                    })
                }
                try {
                    work.await()
                    fail("it was cancelled")
                } catch (_: CancellationException) {
                }
            }
            assertEquals("the third file is not asked for", 2, reads)
            assertEquals(emptyList<String>(), folder.list()!!.toList())
        }
    }

    /** From the demo, as the app does it, after the Task closed. */
    @Test
    fun aThreadsOutputsAreSavedAfterItsTaskClosed() = inFolder { folder ->
        withTimeout(60_000) {
            val c = V2Client.open(DemoChannel(), "test")
            c.inbox(V2Request.InboxApprove("d1", null))
            val record = c.thread("th1")
            val zip = OutputZip(record.thread.title, record.thread.tasks, record.newestOutputs)
            assertEquals("fix-login.zip", zip.name)
            assertEquals(listOf("fix-login/PLAN.md", "fix-login/screenshots/login.png", "fix-login/design/login.html", "fix-login/test-results.txt"), zip.entries.map { it.inside })
            val file = File(folder, zip.name)
            assertEquals(OutputZip.Written(4, emptyList()), zip.write(file, { c.threadOutput("th1", it.terminal, it.path) }))
            assertTrue(unzip(file).getValue("fix-login/screenshots/login.png").size > 100)
        }
    }

    private fun zip(files: List<String>) = OutputZip("Login", listOf(ThreadTask("t1", "QA")), listOf(TaskOutputs("t1", 1, files)))

    private fun unzip(file: File): Map<String, ByteArray> = ZipFile(file).use { zip ->
        zip.entries().asSequence().associate { it.name to zip.getInputStream(it).readBytes() }
    }

    private fun inFolder(body: suspend (File) -> Unit) {
        val folder = Files.createTempDirectory("output-zip").toFile()
        try {
            runBlocking { body(folder) }
        } finally {
            folder.deleteRecursively()
        }
    }
}
