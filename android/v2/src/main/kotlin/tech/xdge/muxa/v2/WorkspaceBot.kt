package tech.xdge.muxa.v2

import kotlinx.serialization.Serializable

/** What a Workspace's built-in Bot did last (ADR 0124), the oldest action first. */
@Serializable
data class WorkspaceBot(val workspace: String, val actions: List<WorkspaceBotAction> = emptyList()) {
    companion object {
        /** Its `muxa.bot`; no Bot of the user can have this name. */
        const val NAME = "@workspace"
    }
}

/**
 * [kind] is `start-task`, `reply`, or one a newer host added. [title] is the Task's,
 * [terminal] its agent, and [error] why the host refused the action.
 */
@Serializable
data class WorkspaceBotAction(
    val at: Long,
    val kind: String,
    val title: String,
    val thread: String? = null,
    val terminal: String? = null,
    val error: String? = null,
)

/** The agent of the Workspace Bot's talk. */
val Terminal.isWorkspaceBot: Boolean get() = isTaskAgent && bot == WorkspaceBot.NAME
