package tech.xdge.muxa.v2

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class HistoryFoldTest {
    @Test
    fun theFirstAndTheNewestEntriesStay() {
        assertNull(HistoryFold.hidden(0))
        assertNull(HistoryFold.hidden(7))
        assertEquals(1..2, HistoryFold.hidden(8))
        assertEquals(1..194, HistoryFold.hidden(200))
    }
}
