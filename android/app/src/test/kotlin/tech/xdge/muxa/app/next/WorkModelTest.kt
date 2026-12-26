package tech.xdge.muxa.app.next

import org.junit.Assert.assertEquals
import org.junit.Test
import tech.xdge.muxa.v2.InboxItem
import tech.xdge.muxa.v2.ItemKind
import tech.xdge.muxa.v2.Paused
import tech.xdge.muxa.v2.Terminal
import tech.xdge.muxa.v2.TerminalStatus
import tech.xdge.muxa.v2.ThreadTask
import tech.xdge.muxa.v2.WorkThread

class WorkModelTest {
    private fun task(id: String, state: String? = null) = Terminal(
        id, null, live = true, status = state?.let { TerminalStatus(it) },
        labels = mapOf("muxa.kind" to "task", "muxa.role" to "agent", "muxa.dir" to "/w/$id"), cols = 80, rows = 24,
    )

    private fun thread(id: String, vararg tasks: String, project: String? = null) =
        WorkThread(id, "app", id, created = 0, tasks = tasks.map { ThreadTask(it, it) }, project = project)

    private fun item(terminal: String) = InboxItem("i", ItemKind.REVIEW, "Review", created = 0, source = "task", terminal = terminal)

    @Test
    fun aThreadWaitsForTheUserThenAnAgentThenNothing() {
        val groups = TerminalGroups.of(listOf(task("t1", "blocked"), task("t2", "working"), task("t3", "done")), listOf(Paused(task("t4"), 1)))
        fun state(t: WorkThread, inbox: List<InboxItem> = emptyList()) = workState(t, inbox, groups)
        assertEquals(TaskState.NEEDS_YOU, state(thread("a", "t2", "t1")))
        assertEquals(TaskState.WORKING, state(thread("a", "t3", "t2")))
        assertEquals(TaskState.IDLE, state(thread("a", "t3", "t4")))
        assertEquals(TaskState.PAUSED, state(thread("a", "t4")))
        assertEquals("an open item of its Task", TaskState.NEEDS_YOU, state(thread("a", "t3"), listOf(item("t3"))))
        assertEquals(TaskState.DONE, state(thread("a", "t1").copy(done = true)))
    }

    @Test
    fun aClosedTaskNoLongerCounts() {
        val groups = TerminalGroups.of(listOf(task("t1", "blocked")))
        val closed = thread("a").copy(tasks = listOf(ThreadTask("t1", "t1", closed = true)))
        assertEquals(TaskState.IDLE, workState(closed, listOf(item("t1")), groups))
    }

    @Test
    fun threadsGroupByProjectWithThoseWithoutOneLast() {
        val states = mapOf("b" to TaskState.NEEDS_YOU, "a" to TaskState.WORKING)
        val threads = listOf(thread("x"), thread("a", project = "login"), thread("b", project = "login"), thread("c", project = "gone"))
        val groups = WorkGroup.of(threads, listOf("docs", "login")) { states[it.id] ?: TaskState.IDLE }
        assertEquals(
            listOf("login" to listOf("b", "a"), "gone" to listOf("c"), null to listOf("x")),
            groups.map { g -> g.project to g.threads.map { it.id } },
        )
    }
}
