package tech.xdge.muxa.app.next

import org.junit.Assert.assertEquals
import org.junit.Test
import tech.xdge.muxa.v2.Terminal
import tech.xdge.muxa.v2.ThreadTask
import tech.xdge.muxa.v2.WorkThread

class ThreadRowsTest {
    private fun terminal(id: String) = Terminal(id, null, live = true, labels = emptyMap(), cols = 80, rows = 24)

    private fun thread(id: String, vararg tasks: String) =
        WorkThread(id, "app", id, created = 0, tasks = tasks.map { ThreadTask(it, it) })

    @Test
    fun onlyAThreadWithSeveralTasksGroupsItsRows() {
        val threads = listOf(thread("a", "t1", "t3"), thread("b", "t2"))
        val rows = ThreadRows.of(listOf("t1", "t2", "t3", "t4").map(::terminal)) { t ->
            threads.firstOrNull { th -> th.tasks.any { it.terminal == t } }
        }
        assertEquals(
            listOf("a" to listOf("t1", "t3"), null to listOf("t2"), null to listOf("t4")),
            rows.map { r -> r.thread?.id to r.tasks.map { it.id } },
        )
    }
}
