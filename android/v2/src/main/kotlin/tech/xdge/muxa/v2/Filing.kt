package tech.xdge.muxa.v2

import kotlinx.serialization.Serializable

/** Where a message without a place went, or may go (ADR 0128). */
@Serializable
data class FilingPlace(val workspace: String, val project: String? = null)

/** A message the user wrote without a place (ADR 0128). */
@Serializable
data class Filing(
    val id: String,
    /** Unix seconds. */
    val at: Long,
    /** `finding`, `choose`, `sent`, or one a newer host added. */
    val state: String,
    val text: String,
    /** The images that go with it (ADR 0134). */
    val images: List<String> = emptyList(),
    val place: FilingPlace? = null,
    /** The Workspace Bot's agent that got it. */
    val terminal: String? = null,
    /** Up to 3 likely places; empty in `choose` means any place. */
    val choices: List<FilingPlace> = emptyList(),
    /** Why it was not sent. */
    val error: String? = null,
) {
    val isSent: Boolean get() = state == "sent"
}

/**
 * What the agent last said to the user's message [text], before the next one; null while it said
 * nothing. The message that starts an agent is in its files, not in its conversation, so there the
 * first turn answers it.
 */
fun List<ChatEntry>.answerTo(text: String): String? {
    val asked = indices.filter { this[it].kind == "user" }
    val from = asked.lastOrNull { this[it].text?.contains(text) == true } ?: asked.singleOrNull() ?: return null
    return drop(from + 1).takeWhile { it.kind != "user" }.lastOrNull { it.kind == "assistant" && !it.text.isNullOrEmpty() }?.text
}
