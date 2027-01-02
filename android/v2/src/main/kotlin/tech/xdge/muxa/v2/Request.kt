package tech.xdge.muxa.v2

import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonArray
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.encodeToJsonElement
import kotlinx.serialization.json.put

/** A request on channel 0. The client adds `id`. */
sealed interface V2Request {
    data object Terminals : V2Request
    data class Attach(val terminal: String, val cols: Int, val rows: Int, val history: Int = 0) : V2Request
    data class Detach(val channel: Int) : V2Request
    /** No places: one folder (ADR 0068). */
    data class StartTask(
        val workspace: String,
        val title: String,
        val goal: String? = null,
        val places: List<PlaceSpec> = emptyList(),
        /** Deprecated and ignored: every agent gets all the Workspace's connections and MCP servers (ADR 0075). */
        val connections: List<String> = emptyList(),
        /** Deprecated and ignored (ADR 0075). */
        val mcp: List<String> = emptyList(),
        val plan: Boolean = false,
        val loop: LoopSpec? = null,
        /** Talks to this Bot of [workspace] (ADR 0083); a valid name with no Bot yet may propose adding it. */
        val bot: String? = null,
        /** Runs Claude Code with Claude in Chrome (ADR 0107); sent only when true. */
        val chrome: Boolean = false,
        /** [Terminal.CLAUDE_CODE]: start on Claude even when the Workspace would fall back to Codex (ADR 0113). Null: the host picks. */
        val agent: String? = null,
        /** The Thread it joins (ADR 0123); null: a new one. */
        val thread: String? = null,
        /** The Project of its new Thread; null: the one of the repo (ADR 0126). */
        val project: String? = null,
    ) : V2Request

    /** Every Thread without its log, the newest first (ADR 0123). */
    data object Threads : V2Request
    data class Thread(val thread: String) : V2Request
    /** To another Project of its Workspace, or to none (ADR 0126). */
    data class ThreadProject(val thread: String, val project: String?) : V2Request
    data class ThreadDone(val thread: String, val done: Boolean, val worktree: WorktreeChoice? = null) : V2Request

    /** Approves the plan the user saw, or lets one that asks go on (ADR 0125). */
    data class PlanApprove(val thread: String, val revision: Int) : V2Request
    data class PlanStop(val thread: String) : V2Request
    data class TaskMessage(val terminal: String, val text: String) : V2Request

    /** A file of the Thread's `outputs` (ADR 0132). */
    data class ThreadOutput(val thread: String, val terminal: String, val path: String) : V2Request

    /** The user's message to the Workspace's Bot (ADR 0124); [thread]: the one it is about. A new Thread goes into [project], where the user wrote it. */
    /** The user saw the Bot's answer to what they wrote there (ADR 0141). */
    data class WorkspaceRead(val workspace: String, val project: String? = null, val thread: String? = null) : V2Request
    data class WorkspaceMessage(val workspace: String, val text: String, val thread: String? = null, val project: String? = null, val images: List<String> = emptyList()) : V2Request

    /** Keeps an image on the host for a message to a Workspace Bot (ADR 0134). */
    class MessageImage(val name: String, val data: ByteArray) : V2Request

    /** A message whose place the host finds (ADR 0128). */
    data class MessageFile(val text: String, val images: List<String> = emptyList()) : V2Request
    data object Filings : V2Request
    data class FilingSend(val filing: String, val place: FilingPlace) : V2Request
    data class FilingDrop(val filing: String) : V2Request
    data object WorkspaceBots : V2Request
    data object Watch : V2Request
    data object GetInbox : V2Request

    /** [today] is the device's local date, `YYYY-MM-DD`. */
    data class ParseCapture(val text: String, val today: String) : V2Request
    data class InboxAdd(val capture: Capture, val note: String? = null) : V2Request
    data class InboxMove(val item: String, val index: Int) : V2Request

    /** Moves the item to the bottom (ADR 0096). */
    data class InboxLater(val item: String) : V2Request
    data class InboxDone(val item: String) : V2Request
    data class InboxReopen(val item: String) : V2Request
    data class InboxDelete(val item: String) : V2Request

    /** Deletes every open and done item created more than [days] (1 to 3650) days ago (ADR 0095). */
    data class InboxDeleteOlder(val days: Int) : V2Request

    /** As [InboxDeleteOlder], only for items whose category is [category]; `""` is the items with none (ADR 0118). */
    data class InboxDeleteCategory(val days: Int, val category: String) : V2Request

    /** Bulk deletes skip a protected item; `inbox-delete` still deletes it (ADR 0118). */
    data class InboxProtect(val item: String) : V2Request
    data class InboxUnprotect(val item: String) : V2Request
    data class TaskReview(val terminal: String, val note: String? = null) : V2Request

    /** A shell beside the Task's agent [terminal], in its working place (ADR 0079). */
    data class TaskShell(val terminal: String) : V2Request

    /** Ends a Task's shell; no other terminal. */
    data class CloseTerminal(val terminal: String) : V2Request

    /** A file into the Task's working place, under `.muxa/uploads/` (ADR 0081). [data] is the file's bytes. */
    class Upload(val terminal: String, val name: String, val data: ByteArray) : V2Request

    /** Closes the Task of the agent [terminal] as Approve does, and marks its open items Done. */
    data class CloseTask(val terminal: String, val worktree: WorktreeChoice? = null) : V2Request

    /** Stops the Task of the agent [terminal] and keeps it, with its places and items (ADR 0104). */
    data class PauseTask(val terminal: String) : V2Request

    /** Runs the paused Task [terminal] again, in the same places with the same labels. */
    data class ResumeTask(val terminal: String) : V2Request

    /** Runs the Task's agent [terminal] again with Claude in Chrome on or off, keeping its conversation (ADR 0107). */
    data class RestartTask(val terminal: String, val chrome: Boolean) : V2Request
    data object PausedTasks : V2Request

    /** The user opened the Task [terminal] on this device; every device's Recent shows it (ADR 0106). */
    data class Opened(val terminal: String) : V2Request

    /** Closes the Task of a Review item. Refused with `would-lose-work` unless [worktree] is [WorktreeChoice.FORCE]. */
    data class InboxApprove(val item: String, val worktree: WorktreeChoice? = null) : V2Request

    /** Types [comment] to the Task's agent and resolves the Review item. */
    data class InboxRequestChanges(val item: String, val comment: String, val images: List<String> = emptyList()) : V2Request

    /** Runs a Failed item's Routine or Task again. */
    data class InboxRetry(val item: String) : V2Request

    /** Applies the item's settings proposal with its revision and marks it Done (ADR 0083); `conflict` when the settings changed. */
    data class InboxApply(val item: String) : V2Request

    /** Accepts or dismisses the item's suggestion (ADR 0084). */
    data class InboxSuggestion(val item: String, val accept: Boolean) : V2Request
    data object Workspaces : V2Request

    /** Each subscription and its agents' last report of the plan limits (ADR 0103). */
    data object Subscriptions : V2Request

    /** Opens the agent's own login for [subscription] in a host terminal, or the one already open (ADR 0103 §7). */
    data class LoginStart(val subscription: String) : V2Request

    /** The tokens agents used on [day] (`YYYY-MM-DD`, null for today), by Workspace and by Task (ADR 0103 §6). */
    data class TokenUsage(val day: String? = null) : V2Request
    /** The disk use of Task places and leftovers (ADR 0102). */
    data object Disk : V2Request
    /** A dry run unless [dryRun] is false; [force] needs [paths]. */
    data class DiskClean(val paths: List<String> = emptyList(), val force: Boolean = false, val dryRun: Boolean = true) : V2Request

    /** The host's resources once (ADR 0105). */
    data object Host : V2Request

    /** What the host still needs before its first Task (ADR 0111). */
    data object HostCheck : V2Request

    /** A `host` notification now and every 10 s, until [HostUnwatch] or the connection ends. */
    data object HostWatch : V2Request
    data object HostUnwatch : V2Request
    data object Routines : V2Request
    data class RunRoutine(val workspace: String, val name: String) : V2Request
    data class ReaderListOf(val terminal: String, val kind: ReaderKind, val html: Boolean = false) : V2Request
    data class ReaderOpen(
        val terminal: String,
        val kind: ReaderKind,
        val path: String,
        val html: Boolean = false,
        val scope: DiffScope = DiffScope.UNCOMMITTED,
    ) : V2Request
    data class ReaderClose(val reader: Int) : V2Request
    /** The listed documents and images under [folder], as one zip (ADR 0101). */
    data class ReaderFolder(val terminal: String, val folder: String) : V2Request
    data object Loops : V2Request
    data class LoopStart(val terminal: String, val spec: LoopSpec = LoopSpec(), val reset: Boolean = false) : V2Request
    data class LoopStop(val terminal: String) : V2Request
    data class ChatOpen(val terminal: String) : V2Request
    data class ChatClose(val chat: Int) : V2Request
    data class ChatImage(val chat: Int, val path: String) : V2Request
    data object GetSettings : V2Request

    /** Applies [ops] in order, all or none; refused with `conflict` unless [revision] is the current one. */
    data class SettingsUpdate(val revision: String, val ops: List<SettingsOp>) : V2Request

    fun json(id: Long): JsonObject = buildJsonObject {
        put("id", id)
        fun type(t: String) = put("type", t)
        fun opt(k: String, v: String?) { if (v != null) put(k, v) }
        fun images(names: List<String>) { if (names.isNotEmpty()) put("images", Json.encodeToJsonElement(names)) }
        when (val r = this@V2Request) {
            Terminals -> type("terminals")
            is Attach -> { type("attach"); put("terminal", r.terminal); put("cols", r.cols); put("rows", r.rows); put("history", r.history) }
            is Detach -> { type("detach"); put("channel", r.channel) }
            is StartTask -> {
                type("start-task"); put("workspace", r.workspace); put("title", r.title); opt("goal", r.goal)
                put("places", buildJsonArray { r.places.forEach { add(placeJson(it)) } })
                // Deprecated (ADR 0075): sent only when a caller still names some.
                if (r.connections.isNotEmpty()) put("connections", buildJsonArray { r.connections.forEach { add(JsonPrimitive(it)) } })
                if (r.mcp.isNotEmpty()) put("mcp", buildJsonArray { r.mcp.forEach { add(JsonPrimitive(it)) } })
                put("plan", r.plan)
                if (r.loop != null) put("loop", json.encodeToJsonElement(r.loop))
                opt("bot", r.bot)
                if (r.chrome) put("chrome", true)
                opt("agent", r.agent)
                opt("thread", r.thread)
                opt("project", r.project)
            }
            Watch -> type("watch")
            GetInbox -> type("inbox")
            is ParseCapture -> { type("parse-capture"); put("text", r.text); put("today", r.today) }
            is InboxAdd -> {
                type("inbox-add"); put("kind", JsonPrimitive(r.capture.kind.wire)); put("title", r.capture.title)
                opt("workspace", r.capture.workspace); opt("due", r.capture.due); opt("note", r.note)
            }
            is InboxMove -> { type("inbox-move"); put("item", r.item); put("index", r.index) }
            is InboxLater -> { type("inbox-later"); put("item", r.item) }
            is InboxDone -> { type("inbox-done"); put("item", r.item) }
            is InboxReopen -> { type("inbox-reopen"); put("item", r.item) }
            is InboxDelete -> { type("inbox-delete"); put("item", r.item) }
            is InboxDeleteOlder -> { type("inbox-delete-older"); put("days", r.days) }
            is InboxDeleteCategory -> { type("inbox-delete-category"); put("days", r.days); put("category", r.category) }
            is InboxProtect -> { type("inbox-protect"); put("item", r.item) }
            is InboxUnprotect -> { type("inbox-unprotect"); put("item", r.item) }
            is TaskReview -> { type("task-review"); put("terminal", r.terminal); opt("note", r.note) }
            is TaskShell -> { type("task-shell"); put("terminal", r.terminal) }
            is CloseTerminal -> { type("close-terminal"); put("terminal", r.terminal) }
            is Upload -> {
                type("upload"); put("terminal", r.terminal); put("name", r.name)
                put("data", java.util.Base64.getEncoder().encodeToString(r.data))
            }
            is CloseTask -> { type("close-task"); put("terminal", r.terminal); opt("worktree", r.worktree?.wire) }
            is PauseTask -> { type("pause-task"); put("terminal", r.terminal) }
            is ResumeTask -> { type("resume-task"); put("terminal", r.terminal) }
            is RestartTask -> { type("restart-task"); put("terminal", r.terminal); put("chrome", r.chrome) }
            PausedTasks -> type("paused-tasks")
            Threads -> type("threads")
            is Thread -> { type("thread"); put("thread", r.thread) }
            is TaskMessage -> { type("task-message"); put("terminal", r.terminal); put("text", r.text) }
            is ThreadOutput -> { type("thread-output"); put("thread", r.thread); put("terminal", r.terminal); put("path", r.path) }
            is WorkspaceRead -> { type("workspace-read"); put("workspace", r.workspace); opt("project", r.project); opt("thread", r.thread) }
            is WorkspaceMessage -> { type("workspace-message"); put("workspace", r.workspace); put("text", r.text); opt("thread", r.thread); opt("project", r.project); images(r.images) }
            is MessageImage -> { type("message-image"); put("name", r.name); put("data", java.util.Base64.getEncoder().encodeToString(r.data)) }
            is MessageFile -> { type("message-file"); put("text", r.text); images(r.images) }
            Filings -> type("filings")
            is FilingSend -> { type("filing-send"); put("filing", r.filing); put("workspace", r.place.workspace); opt("project", r.place.project) }
            is FilingDrop -> { type("filing-drop"); put("filing", r.filing) }
            is PlanApprove -> { type("plan-approve"); put("thread", r.thread); put("revision", r.revision) }
            is PlanStop -> { type("plan-stop"); put("thread", r.thread) }
            WorkspaceBots -> type("workspace-bots")
            is ThreadProject -> { type("thread-project"); put("thread", r.thread); opt("project", r.project) }
            is ThreadDone -> { type("thread-done"); put("thread", r.thread); put("done", r.done); opt("worktree", r.worktree?.wire) }
            is Opened -> { type("opened"); put("terminal", r.terminal) }
            is InboxApprove -> { type("inbox-approve"); put("item", r.item); opt("worktree", r.worktree?.wire) }
            is InboxRequestChanges -> { type("inbox-request-changes"); put("item", r.item); put("comment", r.comment); images(r.images) }
            is InboxRetry -> { type("inbox-retry"); put("item", r.item) }
            is InboxApply -> { type("inbox-apply"); put("item", r.item) }
            is InboxSuggestion -> { type("inbox-suggestion"); put("item", r.item); put("accept", r.accept) }
            Workspaces -> type("workspaces")
            Subscriptions -> type("subscriptions")
            is LoginStart -> { type("login-start"); put("subscription", r.subscription) }
            is TokenUsage -> { type("token-usage"); opt("day", r.day) }
            Disk -> type("disk")
            is DiskClean -> {
                type("disk-clean")
                put("paths", buildJsonArray { r.paths.forEach { add(JsonPrimitive(it)) } })
                put("force", r.force)
                put("dry_run", r.dryRun)
            }
            Host -> type("host")
            HostCheck -> type("host-check")
            HostWatch -> type("host-watch")
            HostUnwatch -> type("host-unwatch")
            Routines -> type("routines")
            is RunRoutine -> { type("run-routine"); put("workspace", r.workspace); put("name", r.name) }
            is ReaderListOf -> { type("reader-list"); put("terminal", r.terminal); put("kind", r.kind.wire); put("html", r.html) }
            is ReaderOpen -> {
                type("reader-open"); put("terminal", r.terminal); put("kind", r.kind.wire); put("path", r.path)
                put("html", r.html); put("scope", r.scope.wire)
            }
            is ReaderClose -> { type("reader-close"); put("reader", r.reader) }
            is ReaderFolder -> { type("reader-folder"); put("terminal", r.terminal); put("folder", r.folder) }
            Loops -> type("loops")
            is LoopStart -> {
                type("loop-start"); put("terminal", r.terminal); put("loop", json.encodeToJsonElement(r.spec)); put("reset", r.reset)
            }
            is LoopStop -> { type("loop-stop"); put("terminal", r.terminal) }
            is ChatOpen -> { type("chat-open"); put("terminal", r.terminal) }
            is ChatClose -> { type("chat-close"); put("chat", r.chat) }
            is ChatImage -> { type("chat-image"); put("chat", r.chat); put("path", r.path) }
            GetSettings -> type("settings")
            is SettingsUpdate -> {
                type("settings-update"); put("revision", r.revision)
                put("ops", buildJsonArray { r.ops.forEach { add(it.json()) } })
            }
        }
    }
}

private fun placeJson(p: PlaceSpec): JsonObject = buildJsonObject {
    when (p) {
        PlaceSpec.Folder -> put("kind", "folder")
        is PlaceSpec.Branch -> {
            put("kind", "branch"); put("repo", p.repo); put("branch", p.branch)
            if (p.base != null) put("base", p.base)
        }
        is PlaceSpec.Read -> { put("kind", "read"); put("repo", p.repo) }
        is PlaceSpec.Existing -> { put("kind", "existing"); put("path", p.path) }
        is PlaceSpec.Checkout -> { put("kind", "checkout"); put("repo", p.repo) }
        PlaceSpec.AllRead -> put("kind", "all-read")
    }
}
