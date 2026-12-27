package tech.xdge.muxa.v2

import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable

/** The user's piece of work (ADR 0123): one or more Tasks. [created] is Unix seconds. */
@Serializable
data class WorkThread(
    val id: String,
    val workspace: String? = null,
    val title: String,
    val created: Long,
    val done: Boolean = false,
    /** The oldest first. */
    val tasks: List<ThreadTask> = emptyList(),
    /** The steps the Workspace Bot proposed (ADR 0125). */
    val plan: ThreadPlan? = null,
    /** The Workspace's Project it belongs to (ADR 0126). */
    val project: String? = null,
    /** The agent the user picked when it began: its next Tasks start on it (ADR 0135). */
    val agent: String? = null,
)

/** [terminal] is the Task's agent, which a restart changes; [closed] is approved or closed. */
@Serializable
data class ThreadTask(
    val terminal: String,
    val title: String,
    val dir: String? = null,
    val closed: Boolean = false,
    /** The Workspace Bot started it (ADR 0124). */
    @SerialName("by_bot") val byBot: Boolean = false,
)

/** What the user or the work said: `task`, `message`, `review`, `reply`, `bot-reply`, `plan`, `accepted`, `approved`, `closed`, or a kind a newer host added. */
@Serializable
data class ThreadEntry(val at: Long, val kind: String, val text: String? = null, val terminal: String? = null)

/** A Thread with its log, the oldest entry first. */
data class ThreadRecord(
    val thread: WorkThread,
    val log: List<ThreadEntry>,
    /** What each Task's last review named; empty from a host before ADR 0132. */
    val outputs: List<TaskOutputs> = emptyList(),
) {
    /** The outputs, the newest review first. */
    val newestOutputs: List<TaskOutputs> get() = outputs.reversed().sortedByDescending { it.at }

    /**
     * The last words of the work for the user: a report, a question, a failure or an
     * answer. [terminal] picks those of one Task.
     */
    fun lastWord(terminal: String? = null): ThreadEntry? = log.lastOrNull {
        it.kind in setOf("review", "bot-reply", "failed", "asked") && !it.text.isNullOrEmpty() &&
            (terminal == null || it.terminal == terminal)
    }
}

/** The files and links that the last review of the Task [terminal] named (ADR 0132). [at] is Unix seconds; [files] are relative to its working place. */
@Serializable
data class TaskOutputs(val terminal: String, val at: Long, val files: List<String> = emptyList(), val links: List<ItemLink> = emptyList())

/** How an output opens. */
enum class OutputKind {
    IMAGE, HTML, MARKDOWN, TEXT;

    companion object {
        fun of(path: String): OutputKind = when (path.substringAfterLast('/').substringAfterLast('.').lowercase()) {
            "png", "jpg", "jpeg", "gif", "webp" -> IMAGE
            "html", "htm" -> HTML
            "md", "markdown" -> MARKDOWN
            else -> TEXT
        }
    }
}
