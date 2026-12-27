package tech.xdge.muxa.v2

/**
 * tmux key names, as `KeyMap` produces them (`C-c`, `M-x`, `S-Up`, `F5`,
 * `BSpace`), turned into the bytes an xterm sends. Protocol v2 carries bytes;
 * the key names stay the app's vocabulary for keys.
 */
object KeyBytes {
    /** The wait between a message and its Return; the server waits as long. */
    const val SUBMIT_PAUSE_MS = 200L

    /**
     * A message typed into an agent: its text, then Return as a write of its
     * own after [SUBMIT_PAUSE_MS]. Claude Code reads a burst of about 65 bytes
     * or more as a paste, and a Return inside a paste is a new line, not a
     * send (docs/findings/claude-code-input.md). Several lines go as one
     * bracketed paste (ADR 0072). Codex ([app], as it reports itself) gets
     * every message so: it guesses a paste from how fast it handles the
     * characters, and no pause is long enough for a long line
     * (docs/findings/codex-input.md).
     */
    fun message(text: String, app: String? = null): Pair<String, String> =
        if (app == Terminal.CODEX || '\n' in text) "\u001b[200~$text\u001b[201~" to "\r" else text to "\r"

    /**
     * Pasted text as a pane sends it, as the Mac's SwiftTerm does: marked when the program asked
     * for it ([bracketed], mode 2004), else with Return for each new line. A control character
     * becomes a space, so the text cannot press a key or end the mark.
     */
    fun paste(text: String, bracketed: Boolean): ByteArray {
        val lines = text.replace("\r\n", "\n").replace('\r', '\n')
        val clean = lines.map { c ->
            when {
                c == '\n' -> if (bracketed) c else '\r'
                c == '\t' -> c
                c < ' ' || c == '\u007f' -> ' '
                else -> c
            }
        }.joinToString("")
        return (if (bracketed) "\u001b[200~$clean\u001b[201~" else clean).toByteArray()
    }

    /** The bytes for one key name; null for a name no terminal sends. */
    fun bytes(name: String): ByteArray? {
        var rest = name
        var ctrl = false
        var alt = false
        var shift = false
        while (rest.length > 2 && rest[1] == '-' && rest[0] in "CMS") {
            when (rest[0]) {
                'C' -> ctrl = true
                'M' -> alt = true
                else -> shift = true
            }
            rest = rest.substring(2)
        }
        val mod = 1 + (if (shift) 1 else 0) + (if (alt) 2 else 0) + (if (ctrl) 4 else 0)
        special(rest, mod)?.let { return it.toByteArray(Charsets.UTF_8) }
        // One character after the modifiers.
        var c = when {
            rest == "Space" -> 0x20
            rest.length == 1 && rest[0].code < 0x80 -> rest[0].code
            else -> return null
        }
        if (ctrl) {
            c = when (c) {
                0x20, 0x40 -> 0
                0x3f -> 0x7f
                in 0x61..0x7a, in 0x41..0x5f -> c and 0x1f
                else -> return null
            }
        }
        return if (alt) byteArrayOf(0x1b, c.toByte()) else byteArrayOf(c.toByte())
    }

    private fun special(key: String, mod: Int): String? {
        val esc = "\u001b"
        fun csi(final: String) = if (mod == 1) "$esc[$final" else "$esc[1;$mod$final"
        fun tilde(n: Int) = if (mod == 1) "$esc[$n~" else "$esc[$n;$mod~"
        fun ss3(final: String) = if (mod == 1) "${esc}O$final" else "$esc[1;$mod$final"
        val alt = ((mod - 1) and 2) != 0
        return when (key) {
            "Up" -> csi("A")
            "Down" -> csi("B")
            "Right" -> csi("C")
            "Left" -> csi("D")
            "Home" -> csi("H")
            "End" -> csi("F")
            "PageUp" -> tilde(5)
            "PageDown" -> tilde(6)
            "IC" -> tilde(2)
            "DC" -> tilde(3)
            "Enter" -> if (alt) "$esc\r" else "\r"
            "Escape" -> esc
            "Tab" -> "\t"
            "BTab" -> "$esc[Z"
            "BSpace" -> if (alt) "$esc\u007f" else "\u007f"
            "F1" -> ss3("P")
            "F2" -> ss3("Q")
            "F3" -> ss3("R")
            "F4" -> ss3("S")
            else -> FUNCTION[key]?.let(::tilde)
        }
    }

    private val FUNCTION = mapOf(
        "F5" to 15, "F6" to 17, "F7" to 18, "F8" to 19, "F9" to 20, "F10" to 21, "F11" to 23, "F12" to 24,
    )
}
