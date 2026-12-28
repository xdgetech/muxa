package tech.xdge.muxa.v2

/**
 * The demo's Workspace Bot (ADR 0124): a fixed rule in place of the model.
 * A message about a picked Thread goes to its open Task; any other starts one.
 */
internal class DemoWorkspaceBot {
    var bots = emptyList<WorkspaceBot>()
        private set
    private var entries = 0

    fun acted(workspace: String, action: WorkspaceBotAction) {
        val before = bots.firstOrNull { it.workspace == workspace } ?: WorkspaceBot(workspace)
        bots = bots.filter { it.workspace != workspace } + before.copy(actions = before.actions + action)
    }

    /** Sets where the message from one place stands; null takes its mark away. */
    fun talk(workspace: String, project: String?, thread: String?, state: BotTalkState?) {
        // A Thread wins over its Project.
        val talk = BotTalk(project.takeIf { thread == null }, thread, state?.id.orEmpty())
        fun after(talks: List<BotTalk>) =
            talks.filterNot { it.project == talk.project && it.thread == talk.thread } + listOfNotNull(talk.takeIf { state != null })
        if (bots.none { it.workspace == workspace }) bots = bots + WorkspaceBot(workspace)
        bots = bots.map { if (it.workspace == workspace) it.copy(talks = after(it.talks)) else it }
    }

    /** The user saw the answer; a message without one keeps its mark. */
    fun read(workspace: String, project: String?, thread: String?) {
        val talk = bots.firstOrNull { it.workspace == workspace }?.talks?.firstOrNull { it.project == project && it.thread == thread }
        if (talk?.known == BotTalkState.UNREAD) talk(workspace, project, thread, null)
    }

    fun entry(kind: String, text: String) = ChatEntry("wb${++entries}", kind, text)

    companion object {
        private const val MAX_TITLE = 48

        /** The first words of the message, as a model would name the work. */
        fun title(text: String): String {
            val line = text.lineSequence().first()
            return if (line.length <= MAX_TITLE) line else line.take(MAX_TITLE - 1) + "…"
        }
    }
}
