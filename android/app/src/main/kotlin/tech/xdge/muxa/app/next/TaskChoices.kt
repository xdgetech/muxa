package tech.xdge.muxa.app.next

import tech.xdge.muxa.v2.AgentKind
import tech.xdge.muxa.v2.InboxItem
import tech.xdge.muxa.v2.LoopChecks
import tech.xdge.muxa.v2.LoopSpec
import tech.xdge.muxa.v2.PlaceSpec
import tech.xdge.muxa.v2.Terminal
import tech.xdge.muxa.v2.WorkThread
import tech.xdge.muxa.v2.Workspace

/** What a new Task starts from: an Inbox item's title, Workspace and note, or nothing. */
/** What Start Task opens with; [host] is the host of the place it was opened from (ADR 0109 §10), [thread] the Thread the Task joins (ADR 0123), [project] the Project the user started it from (ADR 0128). */
data class TaskSeed(
    val title: String = "",
    val workspace: String? = null,
    val goal: String = "",
    val host: String? = null,
    val thread: WorkThread? = null,
    val project: String? = null,
) {
    companion object {
        /** Start Task on [item]: a Decide item's proposal becomes the goal (ADR 0082). */
        fun startTask(item: InboxItem) = TaskSeed(
            item.title, item.workspace, item.proposal?.let { "${it.action} on ${it.target}:\n\n${it.content}" }.orEmpty(),
        )
    }
}

/** A `start-task` request, as the sheet builds it. */
data class TaskDraft(
    val workspace: String,
    val title: String,
    val goal: String?,
    val places: List<PlaceSpec>,
    val plan: Boolean,
    val loop: LoopSpec?,
    /** A talk with this Bot of [workspace] (ADR 0083): one folder, the Bot's Soul and Memory. */
    val bot: String? = null,
    /** Claude Code with Claude in Chrome (ADR 0107); only for a Claude Code Workspace or a Bot. */
    val chrome: Boolean = false,
    /** `claude-code` or `codex` (ADR 0135); null lets the host pick. */
    val agent: String? = null,
    /** The Thread it joins, by its qualified id; null makes a new one (ADR 0123). */
    val thread: String? = null,
    /** The Project of its new Thread; null: the one of the repo (ADR 0126). */
    val project: String? = null,
) {
    companion object {
        /** Talk to [bot], or set up a Bot of that name by talking. */
        fun talk(workspace: String, bot: String) =
            TaskDraft(workspace, "Talk to $bot", null, emptyList(), plan = false, loop = null, bot = bot)

        /**
         * Ask [bot] about [item]: a talk whose goal is the item. The Workspace is the suggested
         * one, else the item's; null when there is none.
         */
        fun ask(item: InboxItem, bot: String): TaskDraft? {
            val workspace = item.suggestion?.workspace ?: item.workspace ?: return null
            val links = item.links.map { l -> l.title?.let { "$it: ${l.url}" } ?: l.url }
            val goal = listOfNotNull(item.title, item.note?.takeIf { it.isNotBlank() }, links.joinToString("\n").ifEmpty { null })
                .joinToString("\n\n")
            return TaskDraft(workspace, "Ask $bot: ${item.title}", goal, emptyList(), plan = false, loop = null, bot = bot)
        }

        /**
         * Resume Task of an item migrated from v1: the agent starts in the old
         * Task's place as it is. Null when the item has no place.
         */
        fun resume(item: InboxItem): TaskDraft? = item.place?.let {
            TaskDraft(it.workspace, item.title.removePrefix(RESUME_PREFIX), null, listOf(PlaceSpec.Existing(it.path)), plan = false, loop = null)
        }

        private const val RESUME_PREFIX = "Resume: "
    }
}

/**
 * What every agent of [ws] gets (ADR 0075), as "This Workspace's agents get: github, linear · MCP: docs";
 * null when it has neither.
 */
fun toolsLine(ws: Workspace): String? {
    val parts = listOfNotNull(
        ws.connections.takeIf { it.isNotEmpty() }?.joinToString(", ") { it.name },
        ws.mcp.takeIf { it.isNotEmpty() }?.joinToString(", ", prefix = "MCP: ") { it.name },
    )
    return if (parts.isEmpty()) null else "This Workspace's agents get: " + parts.joinToString(" · ")
}

/** The wire `Workspace.agent` of Claude Code, the only agent with Claude in Chrome. */
private const val CLAUDE_PROGRAM = "claude"

/** A Task's agent is Claude Code: a talk with a Bot always is, else the agent the host started (ADR 0135), else its Workspace's (by [agents], name to program). */
fun Terminal.runsClaudeCode(agents: Map<String, String?>): Boolean =
    bot != null || agent?.let { it == Terminal.CLAUDE_CODE } ?: (agents[labels["muxa.workspace"]] == CLAUDE_PROGRAM)

/** What the user picked in the Start Task sheet: one repo or none (ADR 0077). */
data class TaskChoices(
    val workspace: String = "",
    val title: String = "",
    val goal: String = "",
    /** Null: no repo; the Task's folder, with every repo read only. */
    val repo: String? = null,
    /** With a repo: read it beside the folder instead of working on a branch. */
    val readOnly: Boolean = false,
    val branch: String = "",
    val plan: Boolean = false,
    /** What a Task that names no agent starts on before any fallback: the Thread's, else the Workspace's. */
    val usual: AgentKind? = null,
    /** Null: the Thread's, else the Workspace's with its fallback (ADR 0135). */
    val agent: AgentKind? = null,
    val chrome: Boolean = false,
    val loop: Boolean = false,
    val check: String = "",
    val maxAttempts: Int = DEFAULT_ATTEMPTS,
    /** Null: the one of [repo]. */
    val project: String? = null,
) {
    /** Claude in Chrome is for Claude Code only. */
    val offersChrome: Boolean get() = (agent ?: usual) == AgentKind.CLAUDE

    val canStart: Boolean
        get() = workspace.isNotEmpty() && title.isNotBlank() && (repo == null || readOnly || branch.isNotBlank())

    /** A new Workspace keeps the title and the goal; its repo, agent, Claude in Chrome and loop start over. */
    fun inWorkspace(ws: Workspace, thread: WorkThread? = null): TaskChoices = copy(
        workspace = ws.name, repo = null, readOnly = false, branch = "",
        usual = AgentKind.ofId(thread?.agent) ?: ws.primary, agent = null, chrome = false,
        loop = false, project = null,
        check = (ws.loop?.checks as? LoopChecks.List)?.commands?.firstOrNull().orEmpty(),
    )

    fun draft(): TaskDraft {
        val places = when {
            repo == null -> listOf(PlaceSpec.AllRead)
            readOnly -> listOf(PlaceSpec.Read(repo))
            else -> listOf(PlaceSpec.Branch(repo, branch.trim()))
        }
        return TaskDraft(
            workspace = workspace,
            title = title.trim(),
            goal = goal.trim().ifEmpty { null },
            places = places,
            plan = plan,
            chrome = chrome && offersChrome,
            agent = agent?.id,
            project = project,
            loop = if (loop) LoopSpec(check = check.trim().ifEmpty { null }, maxAttempts = maxAttempts) else null,
        )
    }

    companion object {
        const val DEFAULT_ATTEMPTS = 3
        const val MAX_ATTEMPTS = 10
    }
}
