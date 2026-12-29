package tech.xdge.muxa.app.next

import org.junit.Assert.assertEquals
import org.junit.Test

class CopiedTextTest {
    @Test
    fun listMarkersCopyAsMarkdownOnTheLineOfTheirItem() {
        assertEquals("- a\n- b\n10. c", plainListText("\u2060•\u2060 \na\n\u2060•\u2060 \nb\n\u206010.\u2060 \nc"))
    }

    @Test
    fun otherTextCopiesAsItIs() {
        val text = "• a bullet someone typed\n    indented 日本語\n\n1. x"
        assertEquals(text, plainListText(text))
    }

    @Test
    fun aCodeSpanIsWhatIsBetweenItsBackticks() {
        assertEquals("a", codeSpanText("`a`"))
        assertEquals("a ` b", codeSpanText("`` a ` b ``"))
        assertEquals("a b", codeSpanText("`a\nb`"))
    }
}
