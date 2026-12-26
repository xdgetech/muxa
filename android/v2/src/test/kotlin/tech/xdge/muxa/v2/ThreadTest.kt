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

    /** A Project (ADR 0126) comes from the request or the repo, and a Thread can move. */
    @Test
    fun aThreadBelongsToAProject() = runBlocking {
        withTimeout(10_000) {
            val c = V2Client.open(DemoChannel(), "test")
            val add = { p: ProjectSpec -> SettingsOp.ProjectAdd("app", p) }
            c.settingsUpdate(c.settings().revision, listOf(add(ProjectSpec("Shop", repos = listOf("app"))), add(ProjectSpec("Tax"))))
            assertEquals(listOf("Shop", "Tax"), c.workspaces().first().projects.map { it.name })
            c.startTask("app", "Cart", places = listOf(PlaceSpec.Branch("app", "cart")))
            val cart = c.threads(5.seconds)!!.first()
            assertEquals("Shop", cart.project)
            c.startTask("app", "Invoices", project = "Tax")
            assertEquals("Tax", c.threads(5.seconds)!!.first().project)
            c.moveThread(cart.id, null)
            assertEquals(null, c.thread(cart.id).thread.project)
            assertTrue(runCatching { c.moveThread(cart.id, "Gone") }.isFailure)
            c.close()
        }
    }

    /** A plan (ADR 0125) starts nothing before the user approves the one they saw. */
    @Test
    fun aPlanStartsAfterItsApproval() = runBlocking {
        withTimeout(10_000) {
            val c = V2Client.open(DemoChannel(), "test")
            c.workspaceMessage("Plan the passkey login.", "app")
            val item = c.inbox().items.first()
            val id = item.thread!!
            assertEquals(ItemKind.DECIDE to null, item.kind to item.terminal)
            c.inbox(V2Request.InboxRequestChanges(item.id, "Smaller steps"))
            val plan = c.thread(id).thread.plan!!
            assertEquals("proposed" to 2, plan.state to plan.revision)
            assertTrue(c.thread(id).thread.tasks.isEmpty())
            assertTrue(runCatching { c.approvePlan(id, 1) }.isFailure)
            c.approvePlan(id, 2)
            val thread = c.thread(id).thread
            assertEquals(listOf("working", "waiting"), thread.plan!!.steps.map { it.state })
            assertEquals(listOf(thread.plan!!.steps[0].terminal), thread.tasks.map { it.terminal })
            assertTrue(c.inbox().items.none { it.thread == id })
            c.stopPlan(id)
            assertEquals("stopped", c.thread(id).thread.plan!!.state)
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
