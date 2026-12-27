package tech.xdge.muxa.v2

import java.time.Instant
import java.time.ZoneOffset
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class MessageImagesTest {
    private fun name(given: String?, number: Int = 1) =
        MessageImages.name(given, "png", Instant.ofEpochSecond(1_798_346_405), number, ZoneOffset.UTC)

    @Test
    fun theTextAndItsImagesAreOneMessage() {
        assertEquals(
            "Fix this\n\nImage: .muxa/uploads/a.png\nImage: .muxa/uploads/b 2.png",
            MessageImages.message("Fix this", listOf(".muxa/uploads/a.png", ".muxa/uploads/b 2.png")),
        )
        assertEquals("Image: a.png", MessageImages.message("", listOf("a.png")))
        assertEquals("Fix this", MessageImages.message("Fix this", emptyList()))
    }

    @Test
    fun aNameHasNoSpaceAndNoFolder() {
        assertEquals("Screenshot-2026-12-27-at-1.11.46-PM.png", name("Screenshot 2026-12-27 at 1.11.46\u202FPM.png"))
        assertEquals("画面-1.png", name("画面 1.heic"))
        assertEquals("hidden.png", name("../.hidden"))
        assertEquals("image-2026-12-27T04-40-05.png", name(null))
        assertEquals("image-2026-12-27T04-40-05-2.png", name(null, 2))
        assertEquals(name(null), name(".."))
        assertTrue(name("画".repeat(200)).toByteArray().size < 255)
    }

    @Test
    fun textWinsOverItsPicture() {
        assertTrue(MessageImages.wins(null))
        assertTrue(MessageImages.wins("https://example.com/a.png"))
        assertFalse(MessageImages.wins("a cell\tof a table"))
        assertFalse(MessageImages.wins("see https://example.com/a.png"))
    }
}
