package tech.xdge.muxa.session

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Test

class CategoryTintTest {
    /** Swift's `CategoryTintTests` expects the same tokens for these labels. */
    @Test
    fun aLabelHasTheSameTintOnEveryPlatform() {
        assertEquals(ThemeToken.needsYou, CategoryTint.token("News"))
        assertEquals(ThemeToken.textMid, CategoryTint.token("Work"))
        assertEquals(ThemeToken.decide, CategoryTint.token("Chief of Staff"))
    }

    @Test
    fun noLabelGetsFailureRed() {
        assertFalse(ThemeToken.failure in CategoryTint.tokens)
    }
}
