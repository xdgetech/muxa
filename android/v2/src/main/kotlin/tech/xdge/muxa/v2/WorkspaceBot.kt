package tech.xdge.muxa.v2

import kotlinx.serialization.Serializable

/**
 * What a Workspace's built-in Bot did last (ADR 0124), the oldest action first. [talks] says where
 * the user's messages stand, one for each place; it is empty on a host before ADR 0141.
 */
@Serializable
data class WorkspaceBot(
    val workspace: String,
    val actions: List<WorkspaceBotAction> = emptyList(),
    val talks: List<BotTalk> = emptyList(),
) {
    companion object {
        /** Its `muxa.bot`; no Bot of the user can have this name. */
        const val NAME = "@workspace"
    }
}

/**
 * The user's last messages to a Workspace Bot from one place (ADR 0141): a Thread, a Project, or the
 * Workspace when it names neither. [state] is a [BotTalkState]'s id, or one a newer host added.
 */
@Serializable
data class BotTalk(val project: String? = null, val thread: String? = null, val state: String) {
    val known: BotTalkState? get() = BotTalkState.entries.firstOrNull { it.id == state }
}

/** The most urgent first. */
enum class BotTalkState(val id: String) {
    /** The Bot asks the user something. */
    WAITING("waiting"),
    WORKING("working"),

    /** The Bot works on something else first. */
    QUEUED("queued"),

    /** It answered, and the user has not seen it. */
    UNREAD("unread"),
}

/** Which part of a Workspace Bot's work a page is about. */
sealed interface BotScope {
    data object Workspace : BotScope

    /** One Project's Threads; null: the ones without a Project. */
    data class Project(val name: String?) : BotScope

    data class Thread(val id: String) : BotScope
}

/**
 * The newest [count] actions of the scope, the newest first. An action belongs to its Thread's
 * Project of now, as [threads] say. One whose place nobody knows is only in the whole Workspace's.
 */
fun List<WorkspaceBotAction>.newest(count: Int, scope: BotScope, threads: List<WorkThread>): List<WorkspaceBotAction> = filter { a ->
    when (scope) {
        BotScope.Workspace -> true
        is BotScope.Thread -> a.thread == scope.id
        is BotScope.Project -> {
            val thread = threads.firstOrNull { it.id == a.thread }
            if (thread != null) thread.project == scope.name else a.project != null && a.project == scope.name
        }
    }
}.takeLast(count).reversed()

/**
 * [kind] is `start-task`, `reply`, or one a newer host added. [title] is the Task's,
 * [terminal] its agent, and [error] why the host refused the action. [project] is set only
 * without a [thread]: the Project the user wrote in (ADR 0141).
 */
@Serializable
data class WorkspaceBotAction(
    val at: Long,
    val kind: String,
    val title: String,
    val thread: String? = null,
    val terminal: String? = null,
    val error: String? = null,
    val project: String? = null,
)

/** The agent of the Workspace Bot's talk. */
val Terminal.isWorkspaceBot: Boolean get() = isTaskAgent && bot == WorkspaceBot.NAME
