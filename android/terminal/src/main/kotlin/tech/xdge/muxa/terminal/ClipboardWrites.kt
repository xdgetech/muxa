package tech.xdge.muxa.terminal

import java.io.ByteArrayOutputStream
import java.util.Base64

/**
 * Finds a program's clipboard writes (OSC 52, `ESC ] 52 ; <sel> ; <base64> BEL|ST`) in its
 * output, which JediTerm ignores. Codex sends its copies this way (docs/findings/codex-clipboard.md).
 * A read (`?` as the payload) is never answered. A sequence may be cut between two feeds.
 */
class ClipboardWrites(private val onWrite: (String) -> Unit) {
    private enum class State { TEXT, ESC, OSC, BODY, BODY_ESC }

    private var state = State.TEXT
    private val body = ByteArrayOutputStream()
    private var tooLong = false

    fun feed(data: ByteArray) {
        for (b in data) step(b.toInt() and 0xff)
    }

    private fun step(b: Int) {
        state = when (state) {
            State.TEXT -> if (b == ESC) State.ESC else State.TEXT
            State.ESC -> if (b == ']'.code) State.OSC.also { start() } else escOrText(b)
            State.OSC, State.BODY -> body(b)
            State.BODY_ESC -> if (b == '\\'.code) State.TEXT.also { finish() } else escOrText(b)
        }
    }

    private fun escOrText(b: Int) = if (b == ESC) State.ESC else State.TEXT

    private fun start() {
        body.reset()
        tooLong = false
    }

    private fun body(b: Int): State = when (b) {
        BEL -> State.TEXT.also { finish() }
        ESC -> State.BODY_ESC
        // CAN and SUB cancel a sequence.
        0x18, 0x1a -> State.TEXT
        else -> {
            if (body.size() < MAX_BODY) body.write(b) else tooLong = true
            State.BODY
        }
    }

    private fun finish() {
        if (tooLong) return
        val text = parse(body.toByteArray()) ?: return
        onWrite(text)
    }

    companion object {
        private const val ESC = 0x1b
        private const val BEL = 0x07

        /** Larger than Codex's own 100,000-byte limit once in base64, with the selection. */
        private const val MAX_BODY = 1 shl 20

        /** The text of `52;<sel>;<base64>`, or null when it is no clipboard write. */
        fun parse(body: ByteArray): String? {
            val text = String(body, Charsets.US_ASCII)
            if (!text.startsWith("52;")) return null
            val payload = text.substringAfter(';').substringAfter(';', missingDelimiterValue = "")
            if (payload.isEmpty() || payload == "?") return null
            val bytes = try {
                Base64.getDecoder().decode(payload)
            } catch (_: IllegalArgumentException) {
                return null
            }
            return if (bytes.isEmpty()) null else String(bytes, Charsets.UTF_8)
        }
    }
}
