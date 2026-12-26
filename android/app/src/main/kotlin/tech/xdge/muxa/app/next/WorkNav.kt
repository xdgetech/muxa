package tech.xdge.muxa.app.next

import androidx.compose.runtime.Stable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.saveable.Saver
import androidx.compose.runtime.saveable.listSaver
import androidx.compose.runtime.setValue

/** Where the Projects place stands (ADR 0128): its list, a Project's page, or a Thread over either. */
@Stable
class WorkNav {
    /** A Thread opened from its page goes back to it. */
    var project: ProjectPlace? by mutableStateOf(null)
        private set

    /** By its qualified id. */
    var thread: String? by mutableStateOf(null)
        private set

    /** The Project's page shows its chat, not its Threads. */
    var chat by mutableStateOf(false)

    /** The list's message field takes the keyboard once. */
    var wantsWriting by mutableStateOf(false)

    fun openProject(p: ProjectPlace, chat: Boolean = false) {
        thread = null
        project = p
        this.chat = chat
    }

    /** [from] is the Project whose page has the Thread; null for the list. */
    fun openThread(id: String, from: ProjectPlace? = null) {
        project = from
        thread = id
    }

    fun back() {
        if (thread != null) thread = null else project = null
    }

    fun write() {
        thread = null
        project = null
        wantsWriting = true
    }

    companion object {
        val Saver: Saver<WorkNav, Any> = listSaver(
            save = { n -> listOf(n.thread, n.chat, n.project?.at?.host, n.project?.at?.workspace, n.project?.project) },
            restore = { s ->
                WorkNav().apply {
                    val host = s[2] as String?
                    val workspace = s[3] as String?
                    project = if (host != null && workspace != null) ProjectPlace(WorkspaceBotPlace(host, workspace), s[4] as String?) else null
                    thread = s[0] as String?
                    chat = s[1] as Boolean
                }
            },
        )
    }
}
