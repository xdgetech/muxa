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

    /** The Workspace Bot (ADR 0124): the first message starts it and a Task, the next one about the Thread goes to that Task. */
    @Test
    fun aMessageStartsATaskAndTheNextOneChangesIt() = runBlocking {
        withTimeout(10_000) {
            val c = V2Client.open(DemoChannel(), "test")
            assertEquals(emptyList<WorkspaceBot>(), c.workspaceBots(5.seconds))
            val bot = c.workspaceMessage("The login fails after an hour.", "app")
            assertTrue(bot.isWorkspaceBot)
            val started = c.workspaceBots(5.seconds)!!.first().actions.single()
            assertEquals("start-task" to null, started.kind to started.error)
            assertTrue(c.thread(started.thread!!).thread.tasks.first().byBot)

            assertEquals(bot.id, c.workspaceMessage("Add a test.", "app", started.thread).id)
            val actions = c.workspaceBots(5.seconds)!!.first().actions
            assertEquals(listOf("start-task", "reply"), actions.map { it.kind })
            assertEquals(started.terminal, actions[1].terminal)
            assertEquals(listOf("task", "message", "message", "bot-reply"), c.thread(started.thread!!).log.map { it.kind })
            assertEquals(listOf("user", "assistant", "user", "assistant"), c.chatOpen(bot.id).second.entries.map { it.kind })
            c.close()
        }
    }
}
