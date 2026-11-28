package tech.xdge.muxa.app.next

import java.time.ZoneOffset
import java.util.Locale
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class ItemAgeTest {
    /** 2026-11-28 15:00 UTC. */
    private val now = 1_795_878_000L

    private fun age(secondsAgo: Long) = ageText(now - secondsAgo, now, ZoneOffset.UTC, Locale.US)

    @Test
    fun theFirstMinuteReadsAsNow() {
        assertEquals("now", age(0))
        assertEquals("now", age(59))
        // A host clock ahead of the device.
        assertEquals("now", age(-30))
    }

    @Test
    fun minutesThenHoursInOneToken() {
        assertEquals("1m", age(60))
        assertEquals("5m", age(5 * 60 + 59))
        assertEquals("59m", age(59 * 60))
        assertEquals("1h", age(3_600))
        assertEquals("3h", age(3 * 3_600 + 1_799))
        assertEquals("23h", age(86_399))
    }

    @Test
    fun olderItemsReadAsYesterdayOrTheDate() {
        // 2026-11-27 09:00, a day and six hours ago.
        assertEquals("yesterday", age(30 * 3_600))
        // 2026-11-24 15:00.
        assertEquals("Nov 24", age(4 * 86_400))
        // 2025-11-28: another year shows it.
        assertEquals("Nov 28, 2025", age(365 * 86_400))
    }

    @Test
    fun theDetailShowsTheDateAndTime() {
        val full = createdText(now - 4 * 86_400, ZoneOffset.UTC, Locale.US)
        assertTrue(full, full.startsWith("Nov 24, 2026"))
        assertTrue(full, full.contains("3:00"))
    }
}
