package tech.xdge.muxa.v2

import java.time.Instant
import java.time.ZoneId
import java.time.format.DateTimeFormatter

/** The rules for images in a message to an agent (ADR 0133). Swift has the same. */
object MessageImages {
    /**
     * The text and its uploaded images as one message. Claude Code and Codex both open an image from
     * its path (docs/findings/agent-images.md).
     */
    fun message(text: String, paths: List<String>): String =
        listOf(text, paths.joinToString("\n") { "Image: $it" }).filter { it.isNotEmpty() }.joinToString("\n\n")

    /**
     * The name an image gets on the host. An odd space looks like a plain one in a path, so no space stays.
     * [given] is null for an image without a file; [number] tells several apart.
     */
    fun name(given: String?, ext: String, at: Instant, number: Int, zone: ZoneId = ZoneId.systemDefault()): String {
        val stem = given.orEmpty().let { if (it.lastIndexOf('.') > it.lastIndexOf('/') + 1) it.substringBeforeLast('.') else it }
        val plain = stem.split(SEPARATOR).filter { it.isNotEmpty() }.joinToString("-").dropWhile { it == '.' || it == '-' }
        // Not half of a character of two UTF-16 units.
        val short = if (plain.codePointCount(0, plain.length) <= MAX_STEM) plain else plain.substring(0, plain.offsetByCodePoints(0, MAX_STEM))
        if (short.isNotEmpty()) return "$short.$ext"
        return "image-${STAMP.withZone(zone).format(at)}${if (number > 1) "-$number" else ""}.$ext"
    }

    /**
     * Whether a paste takes the clipboard's image and not its text. Office apps put a picture beside
     * copied text, so text wins. A browser puts the web address beside a copied image: there the
     * image is what the user copied.
     */
    fun wins(text: String?): Boolean = text.isNullOrBlank() || WEB_ADDRESS.matches(text.trim())

    private const val MAX_STEM = 60
    private val SEPARATOR = Regex("[\\s\\p{Z}\\p{Cntrl}/\\\\]+")
    private val WEB_ADDRESS = Regex("https?://\\S+")
    private val STAMP = DateTimeFormatter.ofPattern("yyyy-MM-dd'T'HH-mm-ss")
}
