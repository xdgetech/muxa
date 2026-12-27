package tech.xdge.muxa.v2

/**
 * What goes with a message, by its recipient: a Task's agent takes any file, and the Workspace Bot
 * what its host can hand on (ADR 0134, 0136). Swift has the same.
 */
enum class BotTakes {
    /** A host before ADR 0134. */
    NOTHING,

    /** A host before ADR 0136 would call another file an image. */
    IMAGES,
    FILES,
    ;

    /** Why files with these [names] cannot go; null when they can. */
    fun refusal(names: List<String>): String? = when {
        this == FILES || names.isEmpty() -> null
        this == NOTHING -> "This host cannot give the Bot a file. Update muxa on the host, or add the file in a Task's Chat."
        names.all(MessageImages::isImage) -> null
        else -> "This host can give the Bot only images. Update muxa on the host, or add the file in a Task's Chat."
    }
}
