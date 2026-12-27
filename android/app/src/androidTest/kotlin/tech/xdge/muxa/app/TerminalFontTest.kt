package tech.xdge.muxa.app

import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.view.ViewGroup
import androidx.activity.ComponentActivity
import androidx.test.core.app.ActivityScenario
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import tech.xdge.muxa.app.pane.TerminalPaneView
import tech.xdge.muxa.app.ui.TerminalFonts

/** The terminal's cells on this device, whatever font its settings pick (ADR 0139). */
@RunWith(AndroidJUnit4::class)
class TerminalFontTest {
    private val context = InstrumentationRegistry.getInstrumentation().targetContext

    @Test
    fun everyStyleFillsTheSameCell() {
        val fonts = TerminalFonts(context.assets)
        for (bold in listOf(false, true)) for (italic in listOf(false, true)) {
            val paint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
                typeface = fonts.of(bold, italic)
                textSize = 100f
            }
            for (c in (' '..'~') + ('─'..'╿')) {
                assertEquals("bold $bold italic $italic U+%04X".format(c.code), 60f, paint.measureText(c.toString()), 1f)
            }
        }
    }

    /** Draws a line of "─" and one of "│" and looks for a gap between the cells. */
    @Test
    fun linesJoinAcrossCells() {
        val line = "─".repeat(20) + "\r\n" + List(5) { "│" }.joinToString("\r\n")
        val bitmap = Bitmap.createBitmap(1000, 600, Bitmap.Config.ARGB_8888)
        ActivityScenario.launch(ComponentActivity::class.java).use { scenario ->
            var view: TerminalPaneView? = null
            scenario.onActivity { activity ->
                view = TerminalPaneView(activity).also {
                    activity.addContentView(it, ViewGroup.LayoutParams(1000, 600))
                    it.screen.reset(20, 6, line.toByteArray())
                }
            }
            assertTrue(view!!.screen.awaitIdle())
            InstrumentationRegistry.getInstrumentation().waitForIdleSync()
            scenario.onActivity { view!!.draw(Canvas(bitmap)) }
        }
        val ground = bitmap.getPixel(999, 599)
        fun ink(x: Int, y: Int) = bitmap.getPixel(x, y).let { p ->
            listOf(Color.red(p) - Color.red(ground), Color.green(p) - Color.green(ground), Color.blue(p) - Color.blue(ground)).any { kotlin.math.abs(it) > 40 }
        }
        val across = (0 until 1000).filter { x -> (0 until 60).any { y -> ink(x, y) } }
        assertTrue("nothing drawn", across.isNotEmpty())
        assertEquals("a gap in the horizontal line", across.last() - across.first() + 1, across.size)
        val down = (100 until 400).filter { y -> (across.first() until across.first() + 60).any { x -> ink(x, y) } }
        assertEquals("a gap in the vertical line", 300, down.size)
    }
}
