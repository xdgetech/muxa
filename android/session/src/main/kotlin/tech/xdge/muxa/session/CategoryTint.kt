package tech.xdge.muxa.session

/**
 * The color of an Inbox category (ADR 0118): one of a few status colors, by a
 * stable hash of the label, so a label has the same color on every device.
 * Swift's `CategoryTint` must pick the same token for a label.
 */
object CategoryTint {
    /** Failure red is left out: on a row it reads as late or failed. */
    val tokens = listOf(ThemeToken.accent, ThemeToken.working, ThemeToken.needsYou, ThemeToken.decide, ThemeToken.textMid)

    fun token(label: String): ThemeToken = tokens[(fnv1a(label) % tokens.size.toUInt()).toInt()]

    /** 32-bit FNV-1a over UTF-8, the same on both platforms. */
    internal fun fnv1a(text: String): UInt =
        text.toByteArray(Charsets.UTF_8).fold(2_166_136_261u) { h, b -> (h xor b.toUByte().toUInt()) * 16_777_619u }
}
