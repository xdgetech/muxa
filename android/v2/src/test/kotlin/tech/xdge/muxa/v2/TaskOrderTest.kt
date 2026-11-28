package tech.xdge.muxa.v2

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class TaskOrderTest {
    private val now = 1_800_000_000_000L
    private val minute = 60_000L
    private val hour = 60 * minute

    private fun task(id: String, state: String? = null, since: Long? = null, opened: Long? = null) = Terminal(
        id, live = true, status = state?.let { TerminalStatus(it) }, cols = 80, rows = 24, stateSinceMs = since, openedMs = opened,
    )

    private val waits: (Terminal) -> Boolean = { it.status?.state == "blocked" }

    private fun ids(ts: List<Terminal>) = ts.map { it.id }

    @Test
    fun aTaskThatJustBecameDoneIsFirstAmongTheDoneRest() {
        val tasks = listOf(task("a", "done", now - hour), task("b", "done", now - 2 * hour), task("c", "done", now - minute))
        val rest = TaskOrder.parts(tasks, now, waits).rest
        assertEquals(listOf("c", "a", "b"), ids(rest))
    }

    @Test
    fun anOpenedTaskStaysInRecentWhenItsStateChanges() {
        val before = listOf(task("a", "working", now - hour, opened = now - minute), task("b", "done", now - 2 * minute))
        assertEquals(listOf("a"), ids(TaskOrder.parts(before, now, waits).recent))
        val after = listOf(task("a", "done", now, opened = now - minute), task("b", "done", now - 2 * minute))
        val parts = TaskOrder.parts(after, now, waits)
        assertEquals(listOf("a"), ids(parts.recent))
        assertEquals(listOf("b"), ids(parts.rest))
    }

    @Test
    fun aTaskThatNeedsYouIsNeverInRecent() {
        val tasks = listOf(task("a", "blocked", now - hour, opened = now - minute), task("b", "done", now, opened = now - 2 * minute))
        val parts = TaskOrder.parts(tasks, now, waits)
        assertEquals(listOf("a"), ids(parts.needsYou))
        assertEquals(listOf("b"), ids(parts.recent))
        assertTrue(parts.rest.isEmpty())
    }

    @Test
    fun recentKeepsEightHoursAndTheLastOpenedFirst() {
        val tasks = listOf(
            task("old", "done", now, opened = now - 9 * hour),
            task("edge", "done", now - minute, opened = now - TaskOrder.RECENT_WINDOW_MS),
            task("new", "done", now - hour, opened = now - minute),
        )
        val parts = TaskOrder.parts(tasks, now, waits)
        assertEquals(listOf("new", "edge"), ids(parts.recent))
        assertEquals(listOf("old"), ids(parts.rest))
    }

    @Test
    fun recentHoldsAtMostFiveTasks() {
        val tasks = (1..6).map { task("t$it", "done", now - it * hour, opened = now - it * minute) }
        val parts = TaskOrder.parts(tasks, now, waits)
        assertEquals(TaskOrder.RECENT_MAX, parts.recent.size)
        assertEquals(listOf("t1", "t2", "t3", "t4", "t5"), ids(parts.recent))
        assertEquals(listOf("t6"), ids(parts.rest))
    }

    @Test
    fun tasksWithoutATimeComeLastInTheServersOrder() {
        val tasks = listOf(task("x"), task("a", "done", now - hour), task("y"), task("b", "working", now - minute), task("z"))
        assertEquals(listOf("b", "a", "x", "y", "z"), ids(TaskOrder.newestFirst(tasks)))
        assertEquals(listOf("b", "a", "x", "y", "z"), ids(TaskOrder.parts(tasks, now, waits).rest))
    }

    @Test
    fun eachTaskIsInOnePart() {
        val tasks = listOf(
            task("n", "blocked", now - hour, opened = now - minute),
            task("r", "working", now - hour, opened = now - minute),
            task("s", "idle", now),
        )
        val parts = TaskOrder.parts(tasks, now, waits)
        val all = ids(parts.needsYou + parts.recent + parts.rest)
        assertEquals(listOf("n", "r", "s"), all)
    }
}
