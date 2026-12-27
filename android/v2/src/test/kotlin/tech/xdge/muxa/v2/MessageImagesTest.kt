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

    @Test
    fun anotherFileIsNamedAsOne() {
        assertEquals("Read\n\nImage: a.PNG\nFile: spec.pdf\nFile: Makefile", MessageImages.message("Read", listOf("a.PNG", "spec.pdf", "Makefile")))
        assertEquals(null, MessageImages.count(emptyList()))
        assertEquals("1 image", MessageImages.count(listOf("a.png")))
        assertEquals("2 images", MessageImages.count(listOf("a.png", "b.webp")))
        assertEquals("2 files", MessageImages.count(listOf("a.png", "b.log")))
    }

    @Test
    fun anOlderHostRefusesWhatItCannotHandOn() {
        assertEquals(null, BotTakes.FILES.refusal(listOf("a.pdf", "a.png")))
        assertEquals(null, BotTakes.IMAGES.refusal(listOf("a.png")))
        assertTrue(BotTakes.IMAGES.refusal(listOf("a.png", "a.pdf")).orEmpty().contains("only images"))
        assertTrue(BotTakes.NOTHING.refusal(listOf("a.png")) != null)
        assertEquals(null, BotTakes.NOTHING.refusal(emptyList()))
    }

    @Test
    fun aFileKeepsItsExtension() {
        fun name(given: String?, number: Int = 1) = MessageImages.fileName(given, Instant.ofEpochSecond(1_798_346_405), number, ZoneOffset.UTC)
        assertEquals("Q4-report.pdf", name("Q4 report.pdf"))
        assertEquals("logs.tar.gz", name("logs.tar.gz"))
        assertEquals("Makefile", name("Makefile"))
        assertEquals("見積-2.xlsx", name("見積 2.xlsx"))
        assertEquals("v1.2-notes", name("v1.2 notes"))
        assertEquals("a-b.log", name("../a\nb.log"))
        assertEquals("env", name(".env"))
        assertEquals("file-2026-12-27T04-40-05-2.csv", name("...csv", 2))
        assertEquals("file-2026-12-27T04-40-05", name(null))
        assertTrue(name("画".repeat(200) + ".markdown").toByteArray().size < 255)
    }
}
