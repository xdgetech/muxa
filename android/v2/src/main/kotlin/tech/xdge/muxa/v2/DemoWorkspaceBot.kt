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
