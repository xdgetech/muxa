package tech.xdge.muxa.app.next

import org.junit.Assert.assertEquals
import org.junit.Test
import tech.xdge.muxa.v2.InboxItem
import tech.xdge.muxa.v2.ItemKind
import tech.xdge.muxa.v2.Paused
import tech.xdge.muxa.v2.ProjectSpec
import tech.xdge.muxa.v2.Terminal
import tech.xdge.muxa.v2.TerminalStatus
import tech.xdge.muxa.v2.ThreadPlan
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
    fun aWaitingThreadSaysWhy() {
        val groups = TerminalGroups.of(listOf(task("t1", "blocked"), task("t2", "done")))
        fun reason(t: WorkThread, vararg kinds: ItemKind) = waitReason(t, kinds.map { item("t2").copy(kind = it) }, groups)
        assertEquals("Asks you a question", reason(thread("a", "t1")))
        assertEquals("Ready for your review", reason(thread("a", "t2"), ItemKind.REVIEW))
        assertEquals("Something failed", reason(thread("a", "t2"), ItemKind.REVIEW, ItemKind.FAILED))
        val plan = ThreadPlan(state = "proposed", revision = 1, summary = "", steps = emptyList())
        assertEquals("A plan waits for your approval", reason(thread("a").copy(plan = plan)))
    }

    /** A Thread that waits for the user hid the Tasks that still work (ADR 0141). */
    @Test
    fun aWaitingThreadSaysWhichTasksWork() {
        val groups = TerminalGroups.of(listOf(task("t1", "done"), task("t2", "working"), task("t3", "working"), task("t4", "working")))
        assertEquals(TaskState.NEEDS_YOU, workState(thread("a", "t1", "t2"), listOf(item("t1")), groups))
        assertEquals("1 Task working", workingBeside(thread("a", "t1", "t2"), groups))
        assertEquals("2 Tasks working", workingBeside(thread("a", "t1", "t2", "t3"), groups))
        assertEquals(null, workingBeside(thread("a", "t1"), groups))
        val closed = thread("a").copy(tasks = listOf(ThreadTask("t4", "t4", closed = true)))
        assertEquals("a closed Task does not count", null, workingBeside(closed, groups))
    }

    @Test
    fun aWaitingThreadHasEachThingToActOnOnce() {
        val groups = TerminalGroups.of(listOf(task("t1", "blocked"), task("t2", "blocked"), task("t3", "done")))
        val plan = ThreadPlan(state = "proposed", revision = 1, summary = "", steps = emptyList())
        val blocked = item("t1").copy(id = "b", kind = ItemKind.DECIDE, waiting = true)
        val review = item("t3")
        val threads = thread("a", "t1", "t2", "t3").copy(plan = plan)
        val waits = waits(threads, listOf(blocked, review, item("other")), groups)
        assertEquals(listOf(blocked, review), waits.items)
        assertEquals("t1 is answered in its item", listOf("t2"), waits.agents.map { it.id })
        assertEquals(true, waits.plan)
        val decide = InboxItem("p", ItemKind.DECIDE, "Approve the plan", created = 0, source = "bot", thread = "a")
        assertEquals("its item approves it", false, waits(threads, listOf(decide), groups).plan)
        assertEquals(0, waits(threads.copy(done = true), listOf(review), groups).count)
    }

    private val at = WorkspaceBotPlace("host", "app")

    @Test
    fun everyProjectIsListedWithTheWorkWithoutOneLast() {
        val states = mapOf("b" to TaskState.NEEDS_YOU, "a" to TaskState.WORKING)
        val threads = listOf(thread("x"), thread("a", project = "login"), thread("b", project = "login"), thread("c", project = "gone"))
        val specs = listOf(ProjectSpec("docs"), ProjectSpec("login"))
        val groups = ProjectGroup.of(at, specs, threads, needsWithout = false) { states[it.id] ?: TaskState.IDLE }
        assertEquals(
            listOf("docs" to emptyList(), "login" to listOf("b", "a"), "gone" to listOf("c"), null to listOf("x")),
            groups.map { g -> g.place.project to g.threads.map { it.id } },
        )
        assertEquals(listOf(specs[0], specs[1], null, null), groups.map { it.spec })
    }

    @Test
    fun workWithoutAProjectShowsOnlyWhenItIsNeeded() {
        fun names(specs: List<ProjectSpec>, done: Boolean) = ProjectGroup.of(at, specs, emptyList(), done) { TaskState.IDLE }.map { it.place.project }
        val docs = listOf(ProjectSpec("docs"))
        assertEquals("the only way to a Workspace without Projects", listOf<String?>(null), names(emptyList(), done = false))
        assertEquals(listOf<String?>("docs"), names(docs, done = false))
        assertEquals("its done Threads stay in reach", listOf("docs", null), names(docs, done = true))
    }
}
