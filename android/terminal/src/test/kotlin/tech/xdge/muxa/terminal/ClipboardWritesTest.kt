package tech.xdge.muxa.terminal

import java.util.Base64
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class ClipboardWritesTest {
    private val text = "一行目 こんにちは\n二行目 copy"
    private val b64 = Base64.getEncoder().encodeToString(text.toByteArray())

    private fun writes(vararg chunks: ByteArray): List<String> {
        val got = mutableListOf<String>()
        val scanner = ClipboardWrites { got += it }
        chunks.forEach(scanner::feed)
        return got
    }

    @Test
    fun codexsCopyEndingInBelIsReadAsUtf8() {
        assertEquals(listOf(text), writes("before\u001b]52;c;$b64\u0007after".toByteArray()))
    }

    @Test
    fun aWriteEndingInStIsRead() {
        assertEquals(listOf(text), writes("\u001b]52;;$b64\u001b\\".toByteArray()))
    }

    @Test
    fun aWriteCutAcrossFeedsIsRead() {
        val bytes = "\u001b]52;c;$b64\u001b\\".toByteArray()
        val chunks = bytes.indices.map { bytes.copyOfRange(it, it + 1) }.toTypedArray()
        assertEquals(listOf(text), writes(*chunks))
    }

    @Test
    fun aReadIsNeverAnswered() {
        assertTrue(writes("\u001b]52;c;?\u0007".toByteArray()).isEmpty())
    }

    @Test
    fun otherOscsAndBadPayloadsAreIgnored() {
        val other = "\u001b]0;title\u0007\u001b]7501;state=done:app=codex\u001b\\\u001b]52;c;@@@\u0007"
        assertTrue(writes(other.toByteArray()).isEmpty())
    }

    @Test
    fun theScreenFeedsItsWritesOnAndStillShowsTheText() {
        val got = mutableListOf<String>()
        val screen = PaneScreen(onClipboard = { got += it })
        screen.reset(20, 1, ByteArray(0))
        screen.feed("\u001b]52;c;$b64\u0007ok".toByteArray())
        assertTrue(screen.awaitIdle())
        assertEquals(listOf(text), got)
        assertEquals(listOf("ok"), screen.rows())
        screen.close()
    }
}
