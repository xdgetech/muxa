package tech.xdge.muxa.app.next

import org.junit.Assert.assertEquals
import org.junit.Test
import tech.xdge.muxa.v2.Terminal
import tech.xdge.muxa.v2.TerminalStatus

class HostIdsTest {
    @Test
    fun theFirstHostKeepsBareIdsAndOthersGetTheirOrdinal() {
        assertEquals("t1", HostIds.qualify("t1", 0))
        assertEquals("t1@2", HostIds.qualify("t1", 2))
        assertEquals("t1" to 0, HostIds.split("t1"))
        assertEquals("t1" to 2, HostIds.split("t1@2"))
        // Only a number after the last @ names a host.
        assertEquals("a@b" to 0, HostIds.split("a@b"))
        assertEquals("a@b" to 1, HostIds.split("a@b@1"))
    }

    @Test
    fun theMergeKeepsEachHostsOrderAndFollowsTheDevice() {
        val mini = listOf("i1", "i2", "i3")
        val studio = listOf("d1@1", "d2@1")
        // The device put studio's d1 between mini's i1 and i2.
        val order = listOf("i1", "d1@1", "i2", "i3", "d2@1")
        assertEquals(listOf("i1", "d1@1", "i2", "i3", "d2@1"), InboxMerge.merge(listOf(mini, studio), order) { it })
        // A device order against a host's own order loses: the host's order is kept.
        val against = listOf("i3", "i2", "i1", "d2@1", "d1@1")
        assertEquals(listOf("i1", "i2", "i3", "d1@1", "d2@1"), InboxMerge.merge(listOf(mini, studio), against) { it })
    }

    @Test
    fun itemsTheDeviceDoesNotKnowGoOnTopTheFirstHostFirst() {
        val merged = InboxMerge.merge(listOf(listOf("new", "i1"), listOf("d9@1", "d1@1")), listOf("d1@1", "i1")) { it }
        assertEquals(listOf("new", "d9@1", "d1@1", "i1"), merged)
    }

    @Test
    fun aMoveAcrossHostsKeepsTheHostIndexAndOneWithinAHostChangesIt() {
        val merged = listOf("i1", "d1@1", "i2", "d2@1")
        fun mini(id: String) = HostIds.ordinalOf(id) == 0

        // i2 above d1@1: still second of mini's, so mini is not asked to move it.
        val across = InboxMerge.moved(merged, 2, 1)
        assertEquals(listOf("i1", "i2", "d1@1", "d2@1"), across)
        assertEquals(1, InboxMerge.hostIndex(across, "i2", ::mini))

        // i2 above i1: mini moves it to its top.
        val within = InboxMerge.moved(merged, 2, 0)
        assertEquals(0, InboxMerge.hostIndex(within, "i2", ::mini))
    }

    @Test
    fun twoHostsWorkspacesOfOneNameStayTwoGroupsSortedByNameThenHost() {
        fun task(id: String, ws: String) = Terminal(
            id, live = true, cols = 80, rows = 24, status = TerminalStatus("working"),
            labels = mapOf("muxa.kind" to "task", "muxa.role" to "agent", "muxa.dir" to "/w/$id", "muxa.workspace" to ws),
        )
        val groups = TerminalGroups.of(listOf(task("t1", "site"), task("t2", "app"), task("t1@1", "app"), task("t2@1", "docs")))
        assertEquals(
            listOf(0 to "app", 1 to "app", 1 to "docs", 0 to "site"),
            groups.byHostWorkspace.map { it.host to it.workspace },
        )
        // One host keeps its own order.
        val one = TerminalGroups.of(listOf(task("t1", "site"), task("t2", "app")))
        assertEquals(listOf("site", "app"), one.byHostWorkspace.map { it.workspace })
    }
}
