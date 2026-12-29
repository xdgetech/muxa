package tech.xdge.muxa.app.next

import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.async
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class MessageDraftsTest {
    private val drafts = MessageDrafts()

    @Test
    fun eachTargetKeepsItsOwnText() {
        drafts[listOf("project", "mini", "app", "web")].text = "Half a sentence"
        assertEquals("", drafts[listOf("project", "studio", "app", "web")].text)
        assertEquals("", drafts[listOf("project-chat", "mini", "app", "web")].text)
        assertEquals("Half a sentence", drafts[listOf("project", "mini", "app", "web")].text)
    }

    @Test
    fun aSendClearsOnlyWhatWent() = runBlocking {
        val draft = drafts[listOf("a")]
        val other = drafts[listOf("b")].apply { text = "Mine" }
        draft.text = "Fix it"
        val answer = CompletableDeferred<Boolean>()
        val sent = async(start = CoroutineStart.UNDISPATCHED) { draft.send { answer.await() } }
        assertTrue(draft.sending)
        assertFalse("one send at a time", draft.send { true })
        draft.text = "Fix it\nand test"
        answer.complete(true)
        assertTrue(sent.await())
        assertEquals("and test", draft.text)
        assertEquals("Mine", other.text)
    }

    @Test
    fun aMessageThatDidNotGoStays() = runBlocking {
        val draft = drafts[listOf("a")].apply { text = "Fix it" }
        assertFalse(draft.send { false })
        assertEquals("Fix it", draft.text)
        assertFalse(draft.sending)
        draft.text = "and test"
        draft.restore("Fix it")
        assertEquals("Fix it\nand test", draft.text)
    }

    @Test
    fun aTextMovesOnlyToAnEmptyField() {
        val (any, thread) = drafts[listOf("any")] to drafts[listOf("thread")]
        any.text = "About this"
        drafts.move(any, thread)
        assertEquals("" to "About this", any.text to thread.text)
        any.text = "Another"
        drafts.move(any, thread)
        assertEquals("Another" to "About this", any.text to thread.text)
    }

    @Test
    fun theTextsComeBackInANewProcess() {
        drafts[listOf("project", "mini")].text = "Half a sentence"
        drafts[listOf("thread", "mini")].text = "x".repeat(200_000)
        val next = MessageDrafts()
        next.restore(drafts.texts())
        assertEquals("Half a sentence", next[listOf("project", "mini")].text)
        assertEquals("too long for the system to keep", "", next[listOf("thread", "mini")].text)
        next[listOf("project", "mini")].text = "Newer"
        next.restore(drafts.texts())
        assertEquals("Newer", next[listOf("project", "mini")].text)
    }
}
