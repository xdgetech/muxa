package tech.xdge.muxa.v2

import java.time.Instant
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.util.Locale

/** The rules for images and other files in a message to an agent (ADR 0133, 0136). Swift has the same. */
object MessageImages {
    /**
     * The text and its uploaded files as one message. Claude Code and Codex both open a file from its
     * path (docs/findings/agent-images.md).
     */
    fun message(text: String, paths: List<String>): String =
        listOf(text, paths.joinToString("\n") { "${if (isImage(it)) "Image" else "File"}: $it" }).filter { it.isNotEmpty() }.joinToString("\n\n")

    /** Whether an agent looks at the file as a picture. The host has the same list. */
    fun isImage(name: String): Boolean = name.substringAfterLast('.', "").lowercase(Locale.ROOT) in IMAGE_TYPES

    /** "1 image" or "2 files", for a line about a message; null without any. */
    fun count(names: List<String>): String? {
        if (names.isEmpty()) return null
        val word = if (names.all(::isImage)) "image" else "file"
        return if (names.size == 1) "1 $word" else "${names.size} ${word}s"
    }

    /** The name a file that is no image gets on the host: it keeps its extension. */
    fun fileName(given: String?, at: Instant, number: Int, zone: ZoneId = ZoneId.systemDefault()): String {
        val (stem, ext) = FILE_NAME.matchEntire(given.orEmpty())?.destructured ?: return plain(given.orEmpty()) ?: stamped("file", at, number, zone)
        return "${plain(stem) ?: stamped("file", at, number, zone)}.$ext"
    }

    /**
     * The name an image gets on the host. An odd space looks like a plain one in a path, so no space stays.
     * [given] is null for an image without a file; [number] tells several apart.
     */
    fun name(given: String?, ext: String, at: Instant, number: Int, zone: ZoneId = ZoneId.systemDefault()): String {
        val stem = given.orEmpty().let { if (it.lastIndexOf('.') > it.lastIndexOf('/') + 1) it.substringBeforeLast('.') else it }
        return "${plain(stem) ?: stamped("image", at, number, zone)}.$ext"
    }

    /** Without spaces, folders and a leading dot, and not too long; null when nothing is left. */
    private fun plain(stem: String): String? {
        val plain = stem.split(SEPARATOR).filter { it.isNotEmpty() }.joinToString("-").dropWhile { it == '.' || it == '-' }
        // Not half of a character of two UTF-16 units.
        val short = if (plain.codePointCount(0, plain.length) <= MAX_STEM) plain else plain.substring(0, plain.offsetByCodePoints(0, MAX_STEM))
        return short.ifEmpty { null }
    }

    private fun stamped(word: String, at: Instant, number: Int, zone: ZoneId) =
        "$word-${STAMP.withZone(zone).format(at)}${if (number > 1) "-$number" else ""}"

    /**
     * Whether a paste takes the clipboard's image and not its text. Office apps put a picture beside
     * copied text, so text wins. A browser puts the web address beside a copied image: there the
     * image is what the user copied.
     */
    fun wins(text: String?): Boolean = text.isNullOrBlank() || WEB_ADDRESS.matches(text.trim())

    private const val MAX_STEM = 60
    private val IMAGE_TYPES = setOf("png", "jpg", "jpeg", "gif", "webp")
    private val FILE_NAME = Regex("(.+)\\.([A-Za-z0-9]{1,10})", RegexOption.DOT_MATCHES_ALL)
    private val SEPARATOR = Regex("[\\s\\p{Z}\\p{Cntrl}/\\\\]+")
    private val WEB_ADDRESS = Regex("https?://\\S+")
    private val STAMP = DateTimeFormatter.ofPattern("yyyy-MM-dd'T'HH-mm-ss")
}
