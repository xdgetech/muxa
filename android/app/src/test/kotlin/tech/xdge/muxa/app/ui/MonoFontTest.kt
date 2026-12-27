package tech.xdge.muxa.app.ui

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import java.awt.Font
import java.awt.font.FontRenderContext
import java.io.File

/** The bundled files themselves: no device or system font takes part (ADR 0140). */
class MonoFontTest {
    private val context = FontRenderContext(null, true, true)

    private fun fonts() = listOf(false, true).flatMap { bold -> listOf(false, true).map { MonoFont.file(bold, it) } }
        .associateWith { Font.createFont(Font.TRUETYPE_FONT, File("../../apple/Muxa/Muxa/Fonts/$it")).deriveFont(100f) }

    @Test
    fun everyStyleHasOneWidthForLettersAndLines() {
        assertEquals(4, fonts().size)
        for ((file, font) in fonts()) {
            for (c in (' '..'~') + ('─'..'╿') + ('█'..'▟')) {
                assertTrue("$file has U+%04X".format(c.code), font.canDisplay(c))
                val width = font.createGlyphVector(context, charArrayOf(c)).getGlyphMetrics(0).advanceX
                assertEquals("$file U+%04X".format(c.code), 60f, width, 0.01f)
            }
        }
    }
}
