package tech.xdge.muxa.v2

import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import kotlin.time.Duration.Companion.seconds

/** Threads (ADR 0123) on the demo server. */
class ThreadTest {
    @Test
    fun aTaskJoinsAThreadAndTheLastOneClosesIt() = runBlocking {
        withTimeout(10_000) {
            val c = V2Client.open(DemoChannel(), "test")
            val (one, _) = c.startTask("app", "One", goal = "Fix it")
            val mine = c.threads(5.seconds)!!.first()
            assertEquals(listOf(one.id), mine.tasks.map { it.terminal })
            val (two, _) = c.startTask("app", "Two", thread = mine.id)
            c.inbox(V2Request.CloseTask(one.id))
            assertFalse(c.thread(mine.id).thread.done)
            c.inbox(V2Request.CloseTask(two.id))
            val record = c.thread(mine.id)
            assertTrue(record.thread.done)
            assertEquals(listOf("task", "task", "closed", "closed"), record.log.map { it.kind })
            c.setThread(mine.id, done = false)
            assertFalse(c.threads(5.seconds)!!.first().done)
            c.close()
        }
    }
}
