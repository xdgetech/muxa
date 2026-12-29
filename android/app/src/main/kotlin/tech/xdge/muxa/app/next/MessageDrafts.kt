package tech.xdge.muxa.app.next

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.saveable.Saver
import androidx.compose.runtime.setValue

/** Whom an unsent message is for. The ids are qualified; [NextModel.draft] tells the hosts apart. */
sealed interface DraftTarget {
    /** The host finds the place (ADR 0128). */
    data object Anywhere : DraftTarget

    /** The field under a Project's Threads. */
    data class Project(val place: ProjectPlace) : DraftTarget

    /** The Bot's Chat on a Project's page. */
    data class ProjectChat(val place: ProjectPlace) : DraftTarget

    /** The Workspace Bot's sheet; null [thread]: any Thread. */
    data class Bot(val place: WorkspaceBotPlace, val thread: String?) : DraftTarget
    data class Thread(val id: String) : DraftTarget

    /** The Chat of a Task's agent, wherever it shows. */
    data class Task(val terminal: String) : DraftTarget

    /** The comment on an Inbox item. */
    data class Item(val id: String) : DraftTarget

    /** The first message of a new talk with a Bot. */
    data class Talk(val host: String?, val workspace: String, val bot: String) : DraftTarget
}

/** The card of a Thread that an unsent text is about, and its agent. */
data class DraftTopic(val card: String, val agent: String?)

/**
 * The unsent text and files for one target. A send holds on to it, so it ends in the right field
 * when the user has moved on.
 */
class MessageDraft(text: String = "") {
    var text by mutableStateOf(text)
    val images = ComposerImages()
    var sending by mutableStateOf(false)
        private set

    /** Set while a Thread's field has something in it. */
    var topic by mutableStateOf<DraftTopic?>(null)
    val isEmpty: Boolean get() = text.isBlank() && images.picked.isEmpty()

    /** Clears what went, and keeps what [deliver] did not send or the user added since. */
    suspend fun send(deliver: suspend () -> Boolean): Boolean {
        if (sending) return false
        val message = text
        sending = true
        try {
            if (!deliver()) return false
            text = UnsentText.left(text, message)
            return true
        } finally {
            sending = false
        }
    }

    /** For a field that empties at once: a message that did not go comes back. */
    fun restore(message: String) {
        text = UnsentText.restored(message, text)
    }
}

object UnsentText {
    /** The part of [now] that was not in the message that went. */
    fun left(now: String, sent: String): String = if (now.startsWith(sent)) now.substring(sent.length).trimStart() else now

    /** A message that did not go comes back before what was written since. */
    fun restored(message: String, now: String): String = if (now.isBlank() || now == message) message else "$message\n$now"
}

/**
 * The unsent messages of one window (ADR 0146). They outlive the screens that show them. The keys
 * hold no number that changes between two runs of the app.
 */
class MessageDrafts {
    private val kept = mutableMapOf<List<String>, MessageDraft>()

    operator fun get(key: List<String>): MessageDraft = kept.getOrPut(key) { MessageDraft() }

    /** The user picked whom the message is for after writing it. A message that waits there stays. */
    fun move(from: MessageDraft, to: MessageDraft) {
        if (from.isEmpty || !to.isEmpty || from.sending || from.images.busy || to.images.busy) return
        to.text = from.text
        to.images.takeFrom(from.images)
        from.text = ""
    }

    /** The texts, for the system to keep while the app's process is gone. A long one is left out: the system's limit ends the app. */
    fun texts(): ArrayList<ArrayList<String>> {
        var room = MAX_SAVED
        val texts = ArrayList<ArrayList<String>>()
        for ((key, draft) in kept) {
            if (draft.text.isBlank() || draft.text.length > room) continue
            room -= draft.text.length
            texts += ArrayList(key + draft.text)
        }
        return texts
    }

    /** What this process already knows is newer. */
    fun restore(texts: List<List<String>>) {
        for (t in texts) kept.getOrPut(t.dropLast(1)) { MessageDraft(t.last()) }
    }

    /** For the UI tests: they share one process, and each starts with empty fields. */
    fun clear() = kept.clear()

    fun saver(): Saver<MessageDrafts, ArrayList<ArrayList<String>>> = Saver({ it.texts() }, { also { d -> d.restore(it) } })

    private companion object {
        const val MAX_SAVED = 100_000
    }
}

fun NextModel.draft(target: DraftTarget): MessageDraft {
    fun id(id: String): List<String> = connections.route(id)?.let { (c, raw) -> listOf(c.key, raw) } ?: listOf("", id)
    fun at(p: WorkspaceBotPlace) = listOf(p.host, p.workspace)
    // A Project can have any name, so none stands for no Project.
    fun at(p: ProjectPlace) = at(p.at) + listOfNotNull(p.project)
    return drafts[
        when (target) {
            DraftTarget.Anywhere -> listOf("anywhere")
            is DraftTarget.Project -> listOf("project") + at(target.place)
            is DraftTarget.ProjectChat -> listOf("project-chat") + at(target.place)
            is DraftTarget.Bot -> listOf("bot") + at(target.place) + target.thread?.let(::id).orEmpty()
            is DraftTarget.Thread -> listOf("thread") + id(target.id)
            is DraftTarget.Task -> listOf("task") + id(target.terminal)
            is DraftTarget.Item -> listOf("item") + id(target.id)
            is DraftTarget.Talk -> listOf("talk", target.host.orEmpty(), target.workspace, target.bot)
        },
    ]
}
