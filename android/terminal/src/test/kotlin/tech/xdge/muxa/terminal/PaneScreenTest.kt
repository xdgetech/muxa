package tech.xdge.muxa.terminal

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class PaneScreenTest {
    @Test
    fun aCharacterCutBetweenTwoFeedsStaysWhole() {
        val screen = PaneScreen()
        val bytes = "日本".toByteArray()
        screen.reset(10, 2, byteArrayOf(0x1b, 'c'.code.toByte()) + bytes.copyOfRange(0, 2))
        screen.feed(bytes.copyOfRange(2, bytes.size))
        assertTrue(screen.awaitIdle())
        assertEquals(listOf("日本"), screen.rows())
        screen.close()
    }

    @Test
    fun textAfterAWideCharacterInAnotherStyleKeepsItsColumn() {
        val screen = PaneScreen()
        screen.reset(10, 1, "\u001bc日本\u001b[31mx".toByteArray())
        assertTrue(screen.awaitIdle())
        assertEquals(listOf("日本x"), screen.rows())
        screen.close()
    }

    @Test
    fun colorsSetBySgrReachTheSnapshot() {
        val screen = PaneScreen()
        screen.reset(20, 1, "\u001bc\u001b[31mred\u001b[32m green\u001b[0m x".toByteArray())
        assertTrue(screen.awaitIdle())
        val runs = screen.snapshot().lines[0]
        val color = { col: Int -> runs.first { col >= it.column && col < it.column + it.text.length }.style.foreground }
        assertEquals(TermColor.Indexed(1), color(0))
        assertEquals(TermColor.Indexed(2), color(4))
        assertEquals(TermColor.Default, color(10))
        screen.close()
    }

    /** Claude Code fullscreen's start (docs/findings/terminal-modes.md). */
    @Test
    fun aFullScreenAgentGetsSgrWheelPresses() {
        val screen = PaneScreen()
        screen.reset(80, 24, "\u001b[?1049h\u001b[?1000h\u001b[?1002h\u001b[?1003h\u001b[?1006h● Ready".toByteArray())
        assertTrue(screen.awaitIdle())
        assertEquals("\u001b[<64;5;10M\u001b[<64;5;10M", String(screen.wheel(up = true, count = 2, col = 4, row = 9)))
        assertEquals("\u001b[<65;1;1M", String(screen.wheel(up = false, count = 1, col = 0, row = 0)))
        screen.close()
    }

    @Test
    fun aProgramThatLeavesTheMouseGetsNoWheelPresses() {
        val screen = PaneScreen()
        screen.reset(80, 24, "\u001b[?1049hvim".toByteArray())
        assertTrue(screen.awaitIdle())
        assertEquals(0, screen.wheel(up = true, count = 3, col = 0, row = 0).size)
        screen.feed("\u001b[?1000;1006h\u001b[?1000l".toByteArray())
        assertTrue(screen.awaitIdle())
        assertEquals(0, screen.wheel(up = true, count = 1, col = 0, row = 0).size)
        screen.close()
    }

    /** herdr-core's first paint turns the mode off, then on when the program set it. */
    @Test
    fun aProgramAsksForMarkedPastes() {
        val screen = PaneScreen()
        screen.reset(80, 24, "\u001b[?2004l\u001b[?2004hcodex".toByteArray())
        assertTrue(screen.awaitIdle())
        assertTrue(screen.bracketsPaste)
        screen.feed("\u001b[?2004l".toByteArray())
        assertTrue(screen.awaitIdle())
        assertFalse(screen.bracketsPaste)
        screen.close()
    }
}
