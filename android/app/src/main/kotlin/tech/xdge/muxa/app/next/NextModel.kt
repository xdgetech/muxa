package tech.xdge.muxa.app.next

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import tech.xdge.muxa.session.Host
import tech.xdge.muxa.session.HostStore
import tech.xdge.muxa.transport.HostKey
import tech.xdge.muxa.transport.KeySetup
import tech.xdge.muxa.transport.TransportError
import tech.xdge.muxa.v2.Capture
import tech.xdge.muxa.v2.ChatEntry
import tech.xdge.muxa.v2.ChatPrompt
import tech.xdge.muxa.v2.DiffScope
import tech.xdge.muxa.v2.DiskRow
import tech.xdge.muxa.v2.HostCheck
import tech.xdge.muxa.v2.HostReport
import tech.xdge.muxa.v2.Inbox
import tech.xdge.muxa.v2.InboxItem
import tech.xdge.muxa.v2.KeyBytes
import tech.xdge.muxa.v2.LoopInfo
import tech.xdge.muxa.v2.LoopSpec
import tech.xdge.muxa.v2.MAX_UPLOAD
import tech.xdge.muxa.v2.Paused
import tech.xdge.muxa.v2.ReaderContent
import tech.xdge.muxa.v2.ReaderKind
import tech.xdge.muxa.v2.ReaderList
import tech.xdge.muxa.v2.Routine
import tech.xdge.muxa.v2.SettingsOp
import tech.xdge.muxa.v2.SubscriptionUsage
import tech.xdge.muxa.v2.Terminal
import tech.xdge.muxa.v2.TokenUsage
import tech.xdge.muxa.v2.V2Client
import tech.xdge.muxa.v2.V2Error
import tech.xdge.muxa.v2.V2Event
import tech.xdge.muxa.v2.V2Request
import tech.xdge.muxa.v2.Workspace
import tech.xdge.muxa.v2.WorktreeChoice
import java.time.LocalDate
import kotlin.time.Duration.Companion.seconds

/**
 * One window's view of the hosts (ADR 0066, 0109): the lists merged across the [connections] every
 * window shares, with qualified ids, and the requests, each sent to the host its id names. The window
 * keeps its own [requestError] and the host its Settings, Bots and Usage show ([scopeKey]).
 * Its state is read on the main thread; [scope] runs there.
 */
class NextModel(val scope: CoroutineScope, val connections: HostConnections) {
    val hosts: HostStore get() = connections.hosts

    /** Why the last request failed, shown until the next one. */
    var requestError: String? by mutableStateOf(null)

    /** The host Settings, Bots, Usage and Host resources show; null or not connected: the first connected one. */
    var scopeKey: String? by mutableStateOf(null)

    val scoped: HostConnection?
        get() = connections.list.firstOrNull { it.key == scopeKey && it.isConnected }
            ?: connections.connected.firstOrNull()
            ?: connections.list.firstOrNull()

    // The merged view

    val inbox: Inbox get() = connections.inbox
    val terminals: List<Terminal> get() = connections.terminals

    /** The paused Tasks (ADR 0104) of every host. */
    val paused: List<Paused> get() = connections.paused

    /** The Thread its sheet shows, by its qualified id (ADR 0123). */
    var openThread by mutableStateOf<String?>(null)

    /** The Workspace Bot's sheet is open (ADR 0124). */
    var openWorkspaceBot by mutableStateOf<WorkspaceBotLink?>(null)

    /** The Workspace the user last picked in the Bot's sheet, which opens on it. */
    var lastWorkspaceBot by mutableStateOf<WorkspaceBotPlace?>(null)

    /** The host that last found the place of a message, by its key (ADR 0128). */
    var lastFilingHost by mutableStateOf<String?>(null)

    /** The messages without a place this run of the app wrote, by [HostFiling.id]. */
    var filedHere by mutableStateOf(emptySet<String>())

    /** The last message sent from each Project's page. */
    var said by mutableStateOf(emptyMap<ProjectPlace, String>())

    /** What the user wrote and did not send. */
    val drafts = MessageDrafts()

    /** The Workspace of the scope host that Settings opens on next. */
    var settingsRequest by mutableStateOf<String?>(null)

    /** Task Loops by qualified agent terminal. */
    val loops: Map<String, LoopInfo> get() = connections.loops

    /** Every live agent waiting on the user, of a Task, a Routine run or a team member (ADR 0086 §7). */
    val needsYou: List<Terminal> get() = connections.needsYou

    /** The waiting agents Home has no item for: Routine runs, talks, and the Tasks of a host before ADR 0121. */
    val needsYouWithoutItem: List<Terminal>
        get() {
            val listed = inbox.items.filter { it.waiting }.mapNotNull { it.terminal }.toSet()
            return needsYou.filterNot { it.id in listed }
        }

    val link: HostConnection.Link get() = connections.link
    val isConnected: Boolean get() = connections.connected.isNotEmpty()
    val demo: Boolean get() = connections.list.any { it.demo != null }

    /** Several hosts: rows carry their host's mark (ADR 0109 §5). */
    val several: Boolean get() = connections.several

    /** The host of a qualified id, when several are connected; null with one host. */
    fun markOf(id: String): String? = if (several) connections.route(id)?.first?.mark else null

    fun hostOf(id: String): HostConnection? = connections.route(id)?.first

    /** A host not connected keeps its rows, dimmed and read-only (ADR 0109 §8). */
    fun isLive(id: String): Boolean = hostOf(id)?.isConnected == true

    /** Whether the host of [key] is connected; a Bot's page is read-only while it is not. */
    fun isLiveHost(key: String?): Boolean = connections.connection(key)?.isConnected == true

    /** The Routines of [key], else of the scope host. */
    fun routinesOf(key: String?): List<Routine> = (connections.connection(key) ?: scoped)?.routines.orEmpty()

    val chats: Map<Int, List<ChatEntry>> get() = connections.list.fold(emptyMap()) { all, c -> all + c.chats }
    val chatPrompts: Map<Int, ChatPrompt> get() = connections.list.fold(emptyMap()) { all, c -> all + c.chatPrompts }
    val chatEnded: Map<Int, String> get() = connections.list.fold(emptyMap()) { all, c -> all + c.chatEnded }
    val readerContents: Map<Int, ReaderContent> get() = connections.list.fold(emptyMap()) { all, c -> all + c.readerContents }
    val readerEnded: Map<Int, String> get() = connections.list.fold(emptyMap()) { all, c -> all + c.readerEnded }

    // The scope host's

    val planUsage: List<SubscriptionUsage> get() = scoped?.planUsage.orEmpty()
    val tokenUsage: TokenUsage? get() = scoped?.tokenUsage
    val hostReport: HostReport? get() = scoped?.hostReport
    val hostError: String? get() = scoped?.hostError

    /** The scope host's lists, for a Bot's page: a Bot's work stays on its host. */
    val scopeInbox: Inbox get() = scoped?.qInbox ?: Inbox.EMPTY
    val scopeTerminals: List<Terminal> get() = scoped?.qTerminals.orEmpty()

    /** The scope host's terminals with its own ids, for screens that match ids the host reports and only show titles. */
    val scopeRawTerminals: List<Terminal> get() = scoped?.terminals.orEmpty()

    /** Each Workspace's agent program on the host of [id]; it decides who offers Claude in Chrome. */
    fun workspaceAgentsOf(id: String): Map<String, String?> = hostOf(id)?.workspaceAgents.orEmpty()

    // Hosts

    /** The host whose key waits for the user's trust, else the scope host. */
    private val trusting: HostConnection? get() = connections.list.firstOrNull { it.untrustedKey != null }

    val untrustedKey: HostKey? get() = trusting?.untrustedKey
    val addingKey: Boolean get() = connections.list.any { it.addingKey }
    val currentHost: Host? get() = (trusting ?: scoped)?.savedHost

    /** Connects a saved host beside the others (ADR 0109 §4). */
    fun connect(id: String) {
        connections.connect(id)
    }

    /** Try the Demo: the in-app server, no host. */
    fun startDemo() = connections.startDemo()

    /** Disconnects [key], or the scope host; its flag clears. */
    fun disconnect(key: String? = null) {
        (key ?: scoped?.key)?.let(connections::disconnect)
    }

    fun trust() = connections.scope.launch { trusting?.trust() }

    fun cancelTrust() {
        trusting?.cancelTrust()
    }

    /** Adds this device's key with the password, then connects (ADR 0109: beside the other hosts). */
    fun setUpKey(id: String, password: String) {
        val c = connections.add(id)
        connections.scope.launch { c.setUpKey(password) }
    }

    /** The `authorized_keys` line for this device, to add by hand. */
    fun authorizedKeyLine(command: String): String? =
        runCatching { KeySetup.authorizedLine(connections.keys.loadOrCreate(), command, KEY_COMMENT) }.getOrNull()

    // Requests

    /** Runs an Inbox request on the host its item names; Capture goes to the first connected host. */
    fun inbox(r: V2Request) = scope.launch { inboxNow(r) }

    suspend fun inboxNow(r: V2Request) {
        when (r) {
            is V2Request.InboxMove -> return move(r.item, r.index)
            is V2Request.InboxLater -> {
                val ids = inbox.items.map { it.id }
                connections.reorder(ids.filter { it != r.item } + r.item)
            }
            // Delete old: every host deletes its own (ADRs 0095 and 0118).
            is V2Request.InboxDeleteOlder, is V2Request.InboxDeleteCategory -> return connections.connected.forEach { c ->
                request(c) { _, client -> c.inbox = client.inbox(r) }
            }
            // Capture adds to the host in scope (ADR 0109 addendum, item 2), as on the Apple apps.
            is V2Request.InboxAdd -> return request(scoped) { c, client -> c.inbox = client.inbox(r) }
            else -> {}
        }
        val (c, raw) = inboxRoute(r) ?: return run { requestError = "Not connected." }
        request(c) { _, client -> c.inbox = client.inbox(raw) }
    }

    /**
     * Moves an item in the merged Inbox: the device's order changes, and the item's host moves it too when
     * its place among that host's items changed (ADR 0109 §7).
     */
    private suspend fun move(item: String, to: Int) {
        val ids = inbox.items.map { it.id }
        val moved = InboxMerge.moved(ids, ids.indexOf(item), to)
        connections.reorder(moved)
        val (c, raw) = connections.route(item) ?: return
        val now = InboxMerge.hostIndex(moved, item) { HostIds.ordinalOf(it) == c.ordinal }
        if (now >= 0 && now != c.inbox.items.indexOfFirst { it.id == raw }) {
            request(c) { _, client -> c.inbox = client.inbox(V2Request.InboxMove(raw, now)) }
        }
    }

    /** The host of an Inbox request's item, and the request with its bare id. */
    private fun inboxRoute(r: V2Request): Pair<HostConnection, V2Request>? {
        fun on(id: String, make: (String) -> V2Request) = connections.route(id)?.let { (c, raw) -> c to make(raw) }
        return when (r) {
            is V2Request.InboxLater -> on(r.item) { V2Request.InboxLater(it) }
            is V2Request.InboxDone -> on(r.item) { V2Request.InboxDone(it) }
            is V2Request.InboxReopen -> on(r.item) { V2Request.InboxReopen(it) }
            is V2Request.InboxDelete -> on(r.item) { V2Request.InboxDelete(it) }
            is V2Request.InboxProtect -> on(r.item) { V2Request.InboxProtect(it) }
            is V2Request.InboxUnprotect -> on(r.item) { V2Request.InboxUnprotect(it) }
            is V2Request.InboxApprove -> on(r.item) { r.copy(item = it) }
            is V2Request.InboxRequestChanges -> on(r.item) { r.copy(item = it) }
            is V2Request.InboxRetry -> on(r.item) { V2Request.InboxRetry(it) }
            is V2Request.InboxApply -> on(r.item) { V2Request.InboxApply(it) }
            is V2Request.InboxSuggestion -> on(r.item) { r.copy(item = it) }
            is V2Request.TaskReview -> on(r.terminal) { r.copy(terminal = it) }
            else -> scoped?.let { it to r }
        }
    }

    /** Capture reads on the host it adds to: the host in scope. */
    suspend fun parseCapture(text: String): Capture? {
        var parsed: Capture? = null
        request(scoped) { _, client -> parsed = client.parseCapture(text, today()) }
        return parsed
    }

    /** Runs [r] on [host], else the scope host: a Routine lives on one host. */
    fun runRoutine(r: Routine, host: String? = null) = scope.launch {
        request(connections.connection(host) ?: scoped) { c, client ->
            client.runRoutine(r.workspace, r.name)
            client.routines().let { (list, problems) -> c.routines = list; c.routineProblems = problems }
        }
    }

    fun refreshRoutines(host: String? = null) = scope.launch {
        request(connections.connection(host) ?: scoped) { c, client -> client.routines().let { (list, problems) -> c.routines = list; c.routineProblems = problems } }
    }

    // Task actions (ADR 0072)

    /**
     * Closes a Review item's Task. Returns the server's message when closing it
     * would lose work and [force] was not given; other failures go to [requestError].
     */
    suspend fun approve(item: String, force: Boolean): String? {
        val (c, raw) = connections.route(item) ?: return null.also { requestError = "Not connected." }
        return closing(c, V2Request.InboxApprove(raw, if (force) WorktreeChoice.FORCE else WorktreeChoice.REMOVE))
    }

    /** Closes a Task by its agent [terminal], as [approve] does; open items end Done. */
    suspend fun closeTask(terminal: String, force: Boolean): String? {
        val (c, raw) = connections.route(terminal) ?: return null.also { requestError = "Not connected." }
        val loss = closing(c, V2Request.CloseTask(raw, if (force) WorktreeChoice.FORCE else WorktreeChoice.REMOVE))
        if (loss == null && requestError == null) c.paused = c.paused.filter { it.terminal.id != raw }
        return loss
    }

    /** Runs a request that closes a Task; the server's message when it would lose work. */
    private suspend fun closing(c: HostConnection, r: V2Request): String? = orLoss(c) { c.inbox = it.inbox(r) }

    /** Runs [close]; the server's message when it would lose work. */
    internal suspend fun orLoss(c: HostConnection, close: suspend (V2Client) -> Unit): String? {
        var loss: String? = null
        request(c) { _, client ->
            try {
                close(client)
            } catch (e: V2Error.Refused) {
                if (e.code != WOULD_LOSE_WORK) throw e
                loss = e.message?.removeSuffix(" (${e.code})") ?: e.code
            }
        }
        return loss
    }

    // Paused Tasks (ADR 0104)

    /** Stops a Task's agent and its shells, and keeps the Task with its places and items. */
    fun pauseTask(terminal: String) = scope.launch {
        val (c, raw) = connections.route(terminal) ?: return@launch
        request(c) { _, client ->
            val record = client.pauseTask(raw)
            if (c.paused.none { it.terminal.id == raw }) c.paused = c.paused + record
            c.terminals = c.terminals.filter { it.id != raw }
        }
    }

    /**
     * Tells the host the user opened a Task, so every device's Recent shows it (ADR 0106). Its
     * `changed` or `paused` notification updates the lists. A host before it refuses the request;
     * that only leaves Recent empty, so the failure is dropped on purpose.
     */
    fun opened(terminal: String) {
        val (c, raw) = connections.route(terminal) ?: return
        val client = c.client ?: return
        val isTask = c.terminals.any { it.id == raw && it.isTask } || c.paused.any { it.terminal.id == raw }
        if (isTask) scope.launch { runCatching { client.opened(raw) } }
    }

    /** Runs a paused Task's agent again; the new agent, or null with [requestError] set. */
    suspend fun resumePaused(terminal: String): Terminal? {
        val (c, raw) = connections.route(terminal) ?: return null
        var started: Terminal? = null
        request(c) { _, client ->
            val (t, _) = client.resumeTask(raw)
            c.paused = c.paused.filter { it.terminal.id != raw }
            if (c.terminals.none { it.id == t.id }) c.terminals = c.terminals + t
            started = t.copy(id = c.qualify(t.id))
        }
        return started
    }

    /**
     * Runs a Task's agent again with Claude in Chrome on or off, keeping its conversation (ADR 0107).
     * Its items move to the new agent. The new agent, or null with [requestError] set.
     */
    suspend fun restartTask(terminal: String, chrome: Boolean): Terminal? {
        val (c, raw) = connections.route(terminal) ?: return null
        var started: Terminal? = null
        request(c) { _, client ->
            val (t, _) = client.restartTask(raw, chrome)
            c.paused = c.paused.filter { it.terminal.id != raw }
            c.terminals = c.terminals.filter { it.id != raw && it.id != t.id } + t
            started = t.copy(id = c.qualify(t.id))
        }
        return started
    }

    /** Runs a Failed item's Routine or Task again; true when it did. */
    suspend fun retry(item: String): Boolean {
        val (c, raw) = connections.route(item) ?: return false
        var ok = false
        request(c) { _, client ->
            c.inbox = client.inbox(V2Request.InboxRetry(raw))
            client.routines().let { (list, problems) -> c.routines = list; c.routineProblems = problems }
            ok = true
        }
        return ok
    }

    /** The Workspaces of [key], else of the scope host. */
    suspend fun workspaces(key: String? = null): List<Workspace>? {
        val c = connections.connection(key) ?: scoped
        var list: List<Workspace>? = null
        request(c) { conn, client ->
            list = client.workspaces()
            list?.let {
                conn.workspaceList = it
                conn.workspaceAgents = conn.agentsOf(it)
            }
        }
        return list
    }

    /** The disk use of Task places and leftovers (ADR 0102); a `du` on the host, so only on request. */
    suspend fun disk(): List<DiskRow>? {
        var rows: List<DiskRow>? = null
        request(scoped) { _, client -> rows = client.disk() }
        return rows
    }

    /** The settings (ADR 0074) of [key], else of the scope host, over its connection. */
    fun settingsHostOf(key: String?): SettingsHost {
        val c = connections.connection(key) ?: scoped
        return object : SettingsHost {
            override suspend fun settings() = connected(c).settings()
            override suspend fun settingsUpdate(revision: String, ops: List<SettingsOp>) = connected(c).settingsUpdate(revision, ops)
        }
    }

    /** The scope host's settings; a screen keys its editor on [scoped] so a new scope reads again. */
    val settingsHost: SettingsHost get() = settingsHostOf(scoped?.key)

    private fun connected(c: HostConnection?): V2Client = c?.client ?: throw IllegalStateException("Not connected.")

    /** Each subscription's limits of [key], else of the scope host, as [loadPlanUsage] last read them. */
    fun planUsageOf(key: String?): List<SubscriptionUsage> = (connections.connection(key) ?: scoped)?.planUsage.orEmpty()

    /**
     * Reads the plan limits and today's tokens again. A failure keeps the last copy and leaves [requestError]
     * alone: an older host refuses the request, and its screens then show "no data yet".
     */
    suspend fun loadPlanUsage(key: String? = null) {
        val c = connections.connection(key) ?: scoped ?: return
        val client = c.client ?: return
        try {
            c.planUsage = client.subscriptions()
        } catch (e: CancellationException) {
            throw e
        } catch (_: Exception) {
            // Kept: the screens show the last copy, or "no data yet".
        }
        try {
            c.tokenUsage = client.tokenUsage()
        } catch (e: CancellationException) {
            throw e
        } catch (_: Exception) {
            // An older host refuses `token-usage`: Usage then shows the limits only.
        }
    }

    /** Opens the login terminal of [subscription] on the scope host (ADR 0103 §7); null with [requestError] set. */
    suspend fun startLogin(subscription: String, host: String? = null): Terminal? {
        var started: Terminal? = null
        request(connections.connection(host) ?: scoped) { c, client ->
            val (t, _) = client.loginStart(subscription)
            if (c.terminals.none { it.id == t.id }) c.terminals = c.terminals + t
            started = t.copy(id = c.qualify(t.id))
        }
        return started
    }

    /** Starts a Task on [host], else the scope host; its agent terminal, or null with [requestError] set. */
    suspend fun startTask(draft: TaskDraft, host: String? = null): Terminal? {
        val conn = connections.connection(host)?.takeIf { it.isConnected } ?: scoped
        var started: Terminal? = null
        request(conn) { c, client ->
            val (t, _) = client.startTask(
                draft.workspace, draft.title, draft.goal, draft.places, plan = draft.plan, loop = draft.loop, bot = draft.bot, chrome = draft.chrome,
                agent = draft.agent, thread = draft.thread?.let { HostIds.split(it).first },
                project = draft.project.takeIf { draft.thread == null },
            )
            if (c.terminals.none { it.id == t.id }) c.terminals = c.terminals + t
            connections.lastStartHost = c.key
            started = t.copy(id = c.qualify(t.id))
        }
        return started
    }

    /** Resume Task: starts the agent in the item's place, then marks the item Done. The agent, or null with [requestError] set. */
    suspend fun resumeTask(item: InboxItem): Terminal? {
        val draft = TaskDraft.resume(item) ?: return null
        val started = startTask(draft, hostOf(item.id)?.key) ?: return null
        inboxNow(V2Request.InboxDone(item.id))
        return started
    }

    /** Applies a Bot's settings proposal (ADR 0083); true when the host took it, else [requestError] says why. */
    suspend fun applyProposal(item: InboxItem): Boolean {
        val (c, raw) = connections.route(item.id) ?: return false
        var ok = false
        request(c) { _, client ->
            try {
                c.inbox = client.inbox(V2Request.InboxApply(raw))
                ok = true
            } catch (e: V2Error.Refused) {
                if (e.code != CONFLICT) throw e
                requestError = "The settings changed since ${item.bot ?: "the Bot"} proposed this. Ask it again."
            }
        }
        return ok
    }

    /** The Bots of [workspace] on the host of [owner]; empty when they cannot be read. Never sets [requestError]. */
    suspend fun botNames(owner: String, workspace: String): List<String> {
        val client = hostOf(owner)?.client ?: return emptyList()
        return try {
            client.settings().workspaces.firstOrNull { it.name == workspace }?.bots.orEmpty().map { it.name }
        } catch (e: CancellationException) {
            throw e
        } catch (_: Exception) {
            emptyList()
        }
    }

    // Chat

    /** Follows the conversation of a Task's agent; it stays in [chats] under the handle until [closeChat]. */
    suspend fun openChat(terminal: String): Int? {
        val (c, raw) = connections.route(terminal) ?: return null
        var opened: Int? = null
        request(c) { _, client ->
            opened = c.chatOpened(client.chatOpen(raw))
        }
        return opened
    }

    /**
     * As [openChat], for an agent that may have just started: its session shows up some seconds after
     * the terminal, so "no Claude Code or Codex runs" is tried again each second before it is an error.
     */
    suspend fun openChatWhenReady(terminal: String, seconds: Int = CHAT_WAIT_SECONDS): Int? {
        val (c, raw) = connections.route(terminal) ?: return null
        repeat(seconds - 1) {
            val client = c.client ?: return openChat(terminal)
            try {
                return c.chatOpened(client.chatOpen(raw))
            } catch (e: V2Error.Refused) {
                if (NOT_STARTED !in e.message.orEmpty()) return openChat(terminal)
                delay(1.seconds)
            }
        }
        return openChat(terminal)
    }

    /** An image that the conversation names (ADR 0151). The failure is the image's, not the page's. */
    suspend fun chatImage(handle: Int?, path: String): Result<ReaderContent> = try {
        val c = handle?.let(connections.handles::owner) ?: error("Not connected.")
        Result.success(c.chatImage(handle, path))
    } catch (e: CancellationException) {
        throw e
    } catch (e: Exception) {
        // The image shows the host's own reason, without its code.
        val why = describe(e).let { if (e is V2Error.Refused) it.removeSuffix(" (${e.code})") else it }
        Result.failure(IllegalStateException(why, e))
    }

    fun closeChat(handle: Int) {
        connections.handles.owner(handle)?.closeChat(handle)
    }

    /**
     * Copies a file into the Task's working place (ADR 0081), then types its
     * path into [terminal], without Enter, for the user to send on.
     */
    fun upload(data: ByteArray, name: String, terminal: String) = scope.launch {
        uploadFile(data, name, terminal)?.let { send(typedPath(it) + " ", terminal) }
    }

    /** Copies a file into the Task's folder and types nothing; null when it did not go, with [requestError] set. */
    suspend fun uploadFile(data: ByteArray, name: String, terminal: String): String? {
        if (!fitsUpload(data, name)) return null
        val (c, raw) = connections.route(terminal) ?: return null.also { requestError = "Not connected." }
        var path: String? = null
        request(c) { _, client -> path = client.upload(data, name, raw) }
        return path
    }

    /** False for a file the host would refuse, with [requestError] set. */
    fun fitsUpload(data: ByteArray, name: String): Boolean {
        if (data.size <= MAX_UPLOAD) return true
        requestError = "$name is larger than ${MAX_UPLOAD / 1024 / 1024} MB."
        return false
    }

    /**
     * Types [text] into the terminal through the channel Focus shows it on.
     * Attaching only for this would resize the agent's terminal.
     */
    fun send(text: String, terminal: String) {
        val (c, ch) = shownChannel(terminal) ?: return
        requestError = null
        scope.launch { runCatching { c.client?.input(ch, text.toByteArray()) } }
    }

    /**
     * Sends a prompt's choice to an agent whose terminal may not be on screen
     * (ADR 0121), then runs [done]. It attaches at the terminal's own size, so
     * nothing resizes.
     */
    fun answer(input: String, terminal: Terminal, done: () -> Unit) {
        val (c, raw) = connections.route(terminal.id) ?: return
        val client = c.client
        if (client == null) {
            requestError = "Not connected. Try again when the host is back."
            return
        }
        requestError = null
        scope.launch {
            try {
                val shown = c.channelOf[raw]
                val ch = shown ?: client.attach(raw, terminal.cols, terminal.rows)
                try {
                    client.input(ch, input.toByteArray())
                } finally {
                    if (shown == null) client.detach(ch)
                }
                done()
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                requestError = describe(e)
            }
        }
    }

    /** Types a message and sends it: the text, then Return on its own after a pause. [lost] runs when the text did not reach it. */
    fun sendMessage(text: String, terminal: Terminal, lost: () -> Unit) {
        val (c, ch) = shownChannel(terminal.id) ?: return lost()
        val client = c.client
        if (client == null) {
            requestError = "Not connected. Try again when the host is back."
            return lost()
        }
        requestError = null
        val (body, submit) = KeyBytes.message(text, terminal.status?.app)
        scope.launch {
            try {
                client.input(ch, body.toByteArray())
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                requestError = "Not sent: ${e.message ?: "try again"}"
                return@launch lost()
            }
            runCatching {
                delay(KeyBytes.SUBMIT_PAUSE_MS)
                client.input(ch, submit.toByteArray())
            }
        }
    }

    /** The raw channel Focus shows [terminal] on, or null with [requestError] set. */
    private fun shownChannel(terminal: String): Pair<HostConnection, Int>? {
        val route = connections.route(terminal)
        val ch = route?.let { (c, raw) -> c.channelOf[raw] }
        if (route == null || ch == null) {
            requestError = "Show the Task's terminal to answer it."
            return null
        }
        return route.first to ch
    }

    // Task Loop

    /** Starts or restarts the loop of a Task's agent. */
    suspend fun startLoop(terminal: String, spec: LoopSpec, reset: Boolean) {
        val (c, raw) = connections.route(terminal) ?: return
        request(c) { _, client -> c.loops = c.loops + (raw to client.loopStart(raw, spec, reset)) }
    }

    fun stopLoop(terminal: String) = scope.launch {
        val (c, raw) = connections.route(terminal) ?: return@launch
        request(c) { _, client -> c.loops = c.loops + (raw to client.loopStop(raw)) }
    }

    // Reader

    /** The files of [kind] in the terminal's folder; documents with HTML ones. */
    suspend fun readerList(terminal: String, kind: ReaderKind): ReaderList? {
        val (c, raw) = connections.route(terminal) ?: return null
        var list: ReaderList? = null
        request(c) { _, client -> list = client.readerList(raw, kind, html = kind == ReaderKind.DOCS) }
        return list
    }

    /** Opens a listed file; its content stays in [readerContents] under the handle until [closeReader]. */
    suspend fun openReader(terminal: String, kind: ReaderKind, path: String, scope: DiffScope): Int? {
        val (c, raw) = connections.route(terminal) ?: return null
        var opened: Int? = null
        request(c) { _, client ->
            val (n, content) = client.readerOpen(raw, kind, path, html = kind == ReaderKind.DOCS, scope = scope)
            val h = c.readerOpened(n)
            c.readerContents = c.readerContents + (h to content)
            opened = h
        }
        return opened
    }

    fun closeReader(handle: Int) {
        connections.handles.owner(handle)?.closeReader(handle)
    }

    /** Runs [body] on [conn]'s client; a failure goes to [requestError]. */
    internal suspend fun request(conn: HostConnection?, body: suspend (HostConnection, V2Client) -> Unit) {
        val client = conn?.client
        if (conn == null || client == null) {
            requestError = "Not connected."
            return
        }
        try {
            requestError = null
            body(conn, client)
        } catch (e: CancellationException) {
            throw e
        } catch (e: V2Error.Refused) {
            requestError = if (e.code == "backend" && conn.engineMissing) ENGINE_MISSING else describe(e)
        } catch (e: Exception) {
            requestError = describe(e)
        }
    }

    // Get started and the install sheet (ADR 0111)

    /** The host Get started is about: the first connected host without a Workspace or a terminal engine. */
    val getStartedHost: HostConnection? get() = connections.list.firstOrNull { it.getStarted && it.isConnected }

    /** Closing the card closes it for that host only. */
    var getStarted: Boolean
        get() = getStartedHost != null
        set(value) {
            if (!value) getStartedHost?.getStarted = false
        }

    val hostCheck: HostCheck? get() = getStartedHost?.hostCheck
    val engineMissing: Boolean get() = getStartedHost?.engineMissing ?: false
    val getStartedWorkspaces: List<Workspace> get() = getStartedHost?.workspaceList.orEmpty()

    /** Reads the host check again, after the user fixed something on the host. */
    suspend fun checkHostAgain() {
        getStartedHost?.checkHostAgain()
    }

    /** muxa is not on a host the user is setting up: the install sheet. */
    val installNeeded: InstallNeeded? get() = connections.list.firstNotNullOfOrNull { it.installNeeded }

    private val installing: HostConnection? get() = connections.list.firstOrNull { it.installNeeded != null }

    /** "Install for me": runs muxa's install line on the host, then checks again. */
    fun installForMe() {
        installing?.let { c -> connections.scope.launch { c.installForMe() } }
    }

    /** "Check again", after the user installed muxa by hand. */
    fun checkInstallAgain() {
        installing?.let { c -> connections.scope.launch { c.checkInstallAgain() } }
    }

    fun closeInstall() {
        installing?.closeInstall()
    }

    // Terminals (Focus)

    /** Attaches [terminal]; its events go to [sink] until [detach]. The channel is an app-wide handle. */
    suspend fun attach(terminal: String, cols: Int, rows: Int, sink: (V2Event) -> Unit): Int? {
        val (c, raw) = connections.route(terminal) ?: return null
        val client = c.client ?: return null
        return try {
            c.attach(client, raw, cols, rows, HISTORY, sink)
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            requestError = describe(e)
            null
        }
    }

    fun detach(channel: Int) {
        connections.handles.owner(channel)?.detach(channel)
    }

    fun input(channel: Int, bytes: ByteArray) {
        connections.handles.owner(channel)?.input(channel, bytes)
    }

    fun resize(channel: Int, cols: Int, rows: Int) {
        connections.handles.owner(channel)?.resize(channel, cols, rows)
    }

    companion object {
        /** The states in which an agent waits on the user. */
        val WAITING = setOf("blocked", "waiting")
        private const val KEY_COMMENT = "muxa-android"
        private const val HISTORY = 2000
        private const val WOULD_LOSE_WORK = "would-lose-work"
        private const val CONFLICT = "conflict"
        private const val CHAT_WAIT_SECONDS = 20

        /** The host's words for an agent whose session has not shown up yet. */
        private const val NOT_STARTED = "no Claude Code or Codex runs"

        /** The device's local date, `YYYY-MM-DD`, as Capture reads `due`. */
        fun today(): String = LocalDate.now().toString()

        fun describe(e: Throwable): String = when (e) {
            is V2Error.Refused if e.code == "version" ->
                "The host runs an older muxa: ${e.message}. Update it with make install on the host."
            is V2Error.Refused if e.code == "daemon" ->
                "muxa is not running on this host. On the host, run: muxa-bridge daemon install"
            is V2Error.Refused -> e.message ?: e.code
            is V2Error.Lost -> "The connection was lost: ${e.message}"
            is TransportError.NotAuthorized -> "The host refused this device's key. Add it in the host's settings."
            is TransportError.SshRefused ->
                "The host does not accept SSH. On a Mac, turn on Remote Login in System Settings › General › Sharing. On Linux, start the SSH server."
            is TransportError.BridgeMissing ->
                "muxa is not installed on this host. Set the host up again with its password to install it."
            is TransportError.InstallFailed -> {
                val tail = e.output.lines().filter { it.isNotBlank() }.takeLast(3).joinToString("\n")
                "The install stopped (exit ${e.exitCode})." + if (tail.isEmpty()) "" else "\n$tail"
            }
            else -> e.message ?: e.toString()
        }

        const val ENGINE_MISSING = "The host has no terminal engine yet. Get started on the Inbox shows how to install it."
    }
}

/** muxa is not on the host the user is setting up (ADR 0111). */
data class InstallNeeded(
    /** The host's id. */
    val id: String,
    val host: String,
    val running: Boolean = false,
    /** Why the last "Install for me" or check stopped. */
    val stopped: String? = null,
)

/** A path a shell and an agent both read as one word. */
internal fun typedPath(path: String): String =
    if (path.all { it.isLetterOrDigit() || it in "._-/" }) path else "'" + path.replace("'", "'\\''") + "'"
