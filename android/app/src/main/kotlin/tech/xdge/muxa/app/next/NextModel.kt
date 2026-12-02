package tech.xdge.muxa.app.next

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import tech.xdge.muxa.app.ClientKeyStore
import tech.xdge.muxa.session.Host
import tech.xdge.muxa.session.HostStore
import tech.xdge.muxa.transport.ByteChannel
import tech.xdge.muxa.transport.FirstLogin
import tech.xdge.muxa.transport.HostKey
import tech.xdge.muxa.transport.KeySetup
import tech.xdge.muxa.transport.SshExec
import tech.xdge.muxa.transport.SshTarget
import tech.xdge.muxa.transport.TransportError
import tech.xdge.muxa.v2.MAX_UPLOAD
import tech.xdge.muxa.v2.Capture
import tech.xdge.muxa.v2.ChatEntry
import tech.xdge.muxa.v2.KeyBytes
import tech.xdge.muxa.v2.ChatPrompt
import tech.xdge.muxa.v2.DemoChannel
import tech.xdge.muxa.v2.DemoContent
import tech.xdge.muxa.v2.DiffScope
import tech.xdge.muxa.v2.DiskRow
import tech.xdge.muxa.v2.HostCheck
import tech.xdge.muxa.v2.HostReport
import tech.xdge.muxa.v2.Inbox
import tech.xdge.muxa.v2.InboxItem
import tech.xdge.muxa.v2.LoopInfo
import tech.xdge.muxa.v2.LoopSpec
import tech.xdge.muxa.v2.Paused
import tech.xdge.muxa.v2.ReaderContent
import tech.xdge.muxa.v2.ReaderKind
import tech.xdge.muxa.v2.ReaderList
import tech.xdge.muxa.v2.Routine
import tech.xdge.muxa.v2.RoutineProblem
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
 * The app on protocol v2 (ADR 0066, 0067): one connection to a host's muxa
 * server, resumed after a network change or a return from the background.
 * It keeps the Inbox, the terminals and the Routines current from events.
 * Its state is read on the main thread; [scope] runs there.
 */
class NextModel(
    val scope: CoroutineScope,
    val hosts: HostStore,
    private val keys: ClientKeyStore,
    private val clientName: String,
) {
    sealed interface Link {
        data object Offline : Link
        data object Connecting : Link
        data object Connected : Link

        /** The connection is gone; it is resumed on its own. */
        data class Reconnecting(val why: String) : Link
        data class Failed(val why: String) : Link
    }

    var link: Link by mutableStateOf(Link.Offline)
        private set
    var hostId: String? by mutableStateOf(null)
        private set
    var demo by mutableStateOf(false)
        private set

    /** A host key the user has not trusted yet; [trust] pins it. */
    var untrustedKey: HostKey? by mutableStateOf(null)
        private set

    /** Logging in with the password to add this device's key. */
    var addingKey by mutableStateOf(false)
        private set
    var inbox by mutableStateOf(Inbox.EMPTY)
        private set
    var terminals by mutableStateOf(emptyList<Terminal>())
        private set

    /** The paused Tasks (ADR 0104), oldest first. */
    var paused by mutableStateOf(emptyList<Paused>())
        private set
    var routines by mutableStateOf(emptyList<Routine>())
        private set

    /** Each Workspace's agent program by its name, as `workspaces` reports it; it decides who offers Claude in Chrome. */
    var workspaceAgents by mutableStateOf(emptyMap<String, String?>())
        private set
    var routineProblems by mutableStateOf(emptyList<RoutineProblem>())
        private set

    /** Why the last request failed, shown until the next one. */
    var requestError: String? by mutableStateOf(null)

    /** Followed conversations by chat number. */
    var chats by mutableStateOf(emptyMap<Int, List<ChatEntry>>())
        private set
    var chatPrompts by mutableStateOf(emptyMap<Int, ChatPrompt>())
        private set

    /** Why a chat ended, until it is closed. */
    var chatEnded by mutableStateOf(emptyMap<Int, String>())
        private set

    /** Task Loops by agent terminal. */
    var loops by mutableStateOf(emptyMap<String, LoopInfo>())
        private set

    /** Open Reader files by reader number, as the server last sent them. */
    var readerContents by mutableStateOf(emptyMap<Int, ReaderContent>())
        private set

    /** Why a Reader file ended, by reader number, until it is closed. */
    var readerEnded by mutableStateOf(emptyMap<Int, String>())
        private set

    /** The host's resources as last reported (ADR 0105), while some screen watches them. */
    var hostReport: HostReport? by mutableStateOf(null)
        private set

    /** Why the host sends no report, such as an older host; null while it does. */
    var hostError: String? by mutableStateOf(null)
        private set

    /** Screens that show the host's resources; the host reports only while this is above 0. */
    private var hostWatchers = 0

    /** The password of a key setup that waits for the user to trust the host key. */
    private var setUpAfterTrust: String? = null

    /** muxa is not on the host the user set up: the install sheet (ADR 0109). */
    var installNeeded: InstallNeeded? by mutableStateOf(null)
        private set

    /** The password of that setup, kept only while the install sheet is open. */
    private var installPassword: String? = null

    /** The host check the first connection got, for Get started. */
    var firstCheck: HostCheck? by mutableStateOf(null)
        private set

    /** The host has no terminal engine: `welcome` came without a backend, and only the host check and Settings answer (ADR 0109). */
    var engineMissing by mutableStateOf(false)
        private set

    /** Get started on the Inbox (ADR 0109): open on a host without a Workspace or a terminal engine, until the first Task starts or the user closes it. */
    var getStarted by mutableStateOf(false)

    /** The host check Get started shows; [firstCheck] until the host answers. */
    var hostCheck: HostCheck? by mutableStateOf(null)
        private set

    /** The Workspaces as `workspaces` last answered. */
    var workspaceList: List<Workspace> by mutableStateOf(emptyList())
        private set

    /** What the demo serves: its server lives with the connection, so a resume starts it again. */
    private var demoContent = DemoContent.STANDARD

    /** The user pressed Disconnect: coming back to the foreground does not connect. */
    private var stayDisconnected = false
    private var client: V2Client? = null
    private var resume = V2Client.State()
    private var events: Job? = null
    private var retry: Job? = null

    /** Where each attached channel's events go (Focus). */
    private val sinks = mutableMapOf<Int, (V2Event) -> Unit>()

    /** The channel each shown terminal is attached on, for Chat's input. */
    private val channelOf = mutableMapOf<String, Int>()

    /** Agents waiting on the user: a short-lived state, never an Inbox item. */
    /** Every live agent waiting on the user, of a Task, a Routine run or a team member (ADR 0086 §7). */
    val needsYou: List<Terminal>
        get() = terminals.filter { it.live && it.isAgent && it.status?.state in WAITING }

    val isConnected: Boolean get() = link == Link.Connected
    val currentHost: Host? get() = hosts.host(hostId)

    // Connecting

    fun connect(id: String) = scope.launch { connectNow(id) }

    private suspend fun connectNow(id: String) {
        val host = hosts.host(id) ?: return
        stayDisconnected = false
        if (hostId != id) forget()
        hostId = id
        demo = false
        hosts.markUsed(id)
        open { SshExec.connect(host.target, keys.loadOrCreate(), host.target.command + " connect") }
    }

    /** Try the Demo: the in-app server, no host. The UI tests also start it as a host just set up ([DemoContent.EMPTY_HOST]). */
    fun startDemo(content: DemoContent = DemoContent.STANDARD) = scope.launch { startDemoNow(content) }

    private suspend fun startDemoNow(content: DemoContent = demoContent) {
        stayDisconnected = false
        forget()
        hostId = null
        demo = true
        demoContent = content
        open { DemoChannel(content) }
    }

    /** Pins the presented host key, then goes on with what it stopped. */
    fun trust() = scope.launch {
        val key = untrustedKey ?: return@launch
        val host = currentHost ?: return@launch
        hosts.upsert(host.copy(target = host.target.copy(hostKey = key)))
        untrustedKey = null
        val password = setUpAfterTrust
        setUpAfterTrust = null
        if (password != null) setUpKeyNow(host.id, password) else connectNow(host.id)
    }

    fun cancelTrust() {
        untrustedKey = null
        setUpAfterTrust = null
        link = Link.Offline
    }

    /**
     * Logs in with the password to find the bridge and check the host, adds this
     * device's key restricted to the bridge it found, then connects. The password
     * is not kept, except while the install sheet is open.
     */
    fun setUpKey(id: String, password: String) = scope.launch { setUpKeyNow(id, password) }

    private suspend fun setUpKeyNow(id: String, password: String) {
        var host = hosts.host(id) ?: return
        hostId = id
        addingKey = true
        try {
            // A command the user typed is theirs; the default one is found.
            if (host.target.command == SshTarget.DEFAULT_COMMAND) {
                val probe = FirstLogin.probe(host.target, password)
                val bridge = probe.bridge
                if (bridge == null) {
                    installPassword = password
                    installNeeded = InstallNeeded(id, host.title)
                    link = Link.Failed(notInstalled(host.title))
                    return
                }
                if (!FirstLogin.isPlainPath(bridge)) {
                    link = Link.Failed(
                        "muxa is at $bridge on ${host.title}. A path with spaces or symbols cannot go into this device's key. Install it into ~/.local/bin.",
                    )
                    return
                }
                firstCheck = HostCheck.decode(probe.report)
                host = host.copy(target = host.target.copy(command = bridge))
                hosts.upsert(host)
            }
            val line = KeySetup.authorizedLine(keys.loadOrCreate(), host.target.command, KEY_COMMENT)
            KeySetup.install(line, host.target, password)
        } catch (e: TransportError.HostKeyMismatch) {
            setUpAfterTrust = password
            untrustedKey = e.presented
            return
        } catch (e: TransportError.NotAuthorized) {
            link = Link.Failed("The host refused the password. Check the user and password.")
            return
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            link = Link.Failed(describe(e))
            return
        } finally {
            addingKey = false
        }
        closeInstall()
        connectNow(id)
    }

    /** "Install for me": runs muxa's install line on the host, then checks again. */
    fun installForMe() = scope.launch {
        val sheet = installNeeded ?: return@launch
        val password = installPassword ?: return@launch
        val host = hosts.host(sheet.id) ?: return@launch
        installNeeded = sheet.copy(running = true, stopped = null)
        try {
            FirstLogin.install(host.target, password)
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            installNeeded = sheet.copy(running = false, stopped = describe(e))
            return@launch
        }
        setUpAgain(sheet, password, "The install finished, but muxa is still not found on ${host.title}.")
    }

    /** "Check again", after the user installed muxa by hand. */
    fun checkInstallAgain() = scope.launch {
        val sheet = installNeeded ?: return@launch
        val password = installPassword ?: return@launch
        setUpAgain(sheet, password, "muxa is still not found on ${sheet.host}.")
    }

    /** Sets the host up again; a sheet still open says why. */
    private suspend fun setUpAgain(sheet: InstallNeeded, password: String, notFound: String) {
        setUpKeyNow(sheet.id, password)
        val still = installNeeded ?: return
        val failed = (link as? Link.Failed)?.why
        val why = if (failed != null && failed != notInstalled(sheet.host)) failed else notFound
        installNeeded = still.copy(running = false, stopped = why)
    }

    /** Closes the install sheet and forgets its password. */
    fun closeInstall() {
        installNeeded = null
        installPassword = null
    }

    private fun notInstalled(host: String) = "muxa is not installed on $host."

    /** The `authorized_keys` line for this device, to add by hand. */
    fun authorizedKeyLine(command: String): String? =
        runCatching { KeySetup.authorizedLine(keys.loadOrCreate(), command, KEY_COMMENT) }.getOrNull()

    fun disconnect() = scope.launch {
        stayDisconnected = true
        retry?.cancel()
        drop()
        link = Link.Offline
    }

    /** Leaves for the background: the server keeps the session for a resume. */
    suspend fun suspend() {
        retry?.cancel()
        drop()
        if (link == Link.Connected) link = Link.Offline
    }

    /** Back in the foreground, or the network came back. */
    suspend fun resumeIfNeeded() {
        if (client != null || link == Link.Connecting || stayDisconnected) return
        if (demo) return startDemoNow()
        hostId?.let { connectNow(it) }
    }

    /** A window's start: resume what it showed, else connect to the host last used. */
    suspend fun resumeOrLastHost() {
        if (client != null || link == Link.Connecting || stayDisconnected) return
        if (demo || hostId != null) return resumeIfNeeded()
        hosts.contents.value.lastUsed?.let { connectNow(it) }
    }

    private suspend fun open(channel: suspend () -> ByteChannel) {
        retry?.cancel()
        drop()
        link = Link.Connecting
        try {
            val c = V2Client.open(channel(), clientName, resume)
            client = c
            listen(c)
            engineMissing = c.backend == null
            if (!engineMissing) c.watch()
            link = Link.Connected
            reload()
            openGetStartedIfNeeded()
        } catch (e: TransportError.HostKeyMismatch) {
            untrustedKey = e.presented
            link = Link.Failed("Check the host key before you trust it.")
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            link = Link.Failed(describe(e))
        }
    }

    private fun listen(c: V2Client) {
        events = scope.launch {
            for (e in c.events) handle(e, c)
        }
    }

    private suspend fun handle(e: V2Event, c: V2Client) {
        when (e) {
            is V2Event.InboxChanged -> inbox = e.inbox
            is V2Event.Changed -> {
                val at = terminals.indexOfFirst { it.id == e.terminal.id }
                terminals = if (at < 0) terminals + e.terminal else terminals.toMutableList().also { it[at] = e.terminal }
            }
            is V2Event.Removed -> terminals = terminals.filter { it.id != e.terminal }
            V2Event.Resync -> terminals = runCatching { c.terminals() }.getOrDefault(terminals)
            is V2Event.Output -> sinks[e.channel]?.invoke(e)
            is V2Event.Paint -> sinks[e.channel]?.invoke(e)
            is V2Event.Closed -> sinks[e.channel]?.invoke(e)
            is V2Event.Chat -> chats[e.chat]?.let { entries ->
                chats = chats + (e.chat to e.update.appliedTo(entries))
                chatPrompts = e.update.prompt?.let { chatPrompts + (e.chat to it) } ?: (chatPrompts - e.chat)
            }
            is V2Event.ChatEnded -> {
                chats = chats - e.chat
                chatPrompts = chatPrompts - e.chat
                chatEnded = chatEnded + (e.chat to e.reason)
            }
            is V2Event.Loops -> loops = e.loops.associateBy { it.terminal }
            is V2Event.Host -> hostReport = e.report
            is V2Event.PausedChanged -> paused = e.paused
            is V2Event.Reader -> if (e.reader in readerContents) readerContents = readerContents + (e.reader to e.content)
            is V2Event.ReaderEnded -> {
                readerContents = readerContents - e.reader
                readerEnded = readerEnded + (e.reader to e.reason)
            }
            is V2Event.Lost -> {
                // The server closes chats and Reader files with the connection.
                chatEnded = chatEnded + chats.keys.associateWith { "The connection was lost. Open the chat again." }
                chats = emptyMap()
                chatPrompts = emptyMap()
                readerEnded = readerEnded + readerContents.keys.associateWith { "The connection was lost. Open the file again." }
                readerContents = emptyMap()
                resume = c.state()
                client = null
                link = Link.Reconnecting(e.reason)
                reconnectSoon()
            }
        }
    }

    /** Tries again with growing waits while the connection is down. */
    private fun reconnectSoon() {
        retry = scope.launch {
            var wait = 1.seconds
            while (isActive) {
                delay(wait)
                if (client != null) return@launch
                resumeIfNeeded()
                if (isConnected) return@launch
                wait = minOf(wait * 2, 30.seconds)
            }
        }
    }

    private suspend fun reload() = request { c ->
        if (engineMissing) {
            // Terminals, the Inbox and Routines need the engine; Workspaces do not.
            workspaceList = runCatching { c.workspaces() }.getOrDefault(emptyList())
            return@request
        }
        inbox = c.inbox()
        terminals = c.terminals()
        c.routines().let { (r, p) -> routines = r; routineProblems = p }
        loops = c.loops().associateBy { it.terminal }
        // A watch ends with its connection.
        if (hostWatchers > 0) startHostWatch(c)
        paused = c.pausedTasks(PAUSED_WAIT) ?: emptyList()
        workspaceList = c.workspaces()
        workspaceAgents = agentsOf(workspaceList)
    }

    // Get started (ADR 0109)

    private suspend fun openGetStartedIfNeeded() {
        if (!engineMissing && workspaceList.isNotEmpty()) return
        getStarted = true
        hostCheck = hostCheck ?: firstCheck
        checkHostAgain()
    }

    /** Reads the host check again, after the user fixed something on the host. An older host has none. */
    suspend fun checkHostAgain() {
        val c = client ?: return
        try {
            hostCheck = c.hostCheck()
        } catch (e: CancellationException) {
            throw e
        } catch (_: Exception) {
            // Get started then shows its steps without the check.
        }
    }

    private fun agentsOf(list: List<Workspace>) = list.associate { it.name to it.agent }

    private suspend fun drop() {
        events?.cancel()
        client?.let {
            resume = it.state()
            it.close()
        }
        client = null
    }

    /** A new host or the demo: nothing of the old session carries over. */
    private fun forget() {
        resume = V2Client.State()
        sinks.clear()
        inbox = Inbox.EMPTY
        terminals = emptyList()
        paused = emptyList()
        workspaceAgents = emptyMap()
        workspaceList = emptyList()
        hostCheck = null
        getStarted = false
        engineMissing = false
        routines = emptyList()
        routineProblems = emptyList()
        readerContents = emptyMap()
        readerEnded = emptyMap()
        loops = emptyMap()
        hostReport = null
        hostError = null
        chats = emptyMap()
        chatPrompts = emptyMap()
        chatEnded = emptyMap()
        channelOf.clear()
    }

    // Requests

    /** Runs an Inbox request; the reply replaces the Inbox. */
    fun inbox(r: V2Request) = scope.launch { inboxNow(r) }

    suspend fun inboxNow(r: V2Request) = request { inbox = it.inbox(r) }

    suspend fun parseCapture(text: String): Capture? {
        var parsed: Capture? = null
        request { parsed = it.parseCapture(text, today()) }
        return parsed
    }

    fun runRoutine(r: Routine) = scope.launch {
        request {
            it.runRoutine(r.workspace, r.name)
            it.routines().let { (list, problems) -> routines = list; routineProblems = problems }
        }
    }

    // Task actions (ADR 0072)

    /**
     * Closes a Review item's Task. Returns the server's message when closing it
     * would lose work and [force] was not given; other failures go to [requestError].
     */
    suspend fun approve(item: String, force: Boolean): String? =
        closing(V2Request.InboxApprove(item, if (force) WorktreeChoice.FORCE else WorktreeChoice.REMOVE))

    /** Closes a Task by its agent [terminal], as [approve] does; open items end Done. */
    suspend fun closeTask(terminal: String, force: Boolean): String? {
        val loss = closing(V2Request.CloseTask(terminal, if (force) WorktreeChoice.FORCE else WorktreeChoice.REMOVE))
        if (loss == null && requestError == null) paused = paused.filter { it.terminal.id != terminal }
        return loss
    }

    /** Runs a request that closes a Task; the server's message when it would lose work. */
    private suspend fun closing(r: V2Request): String? {
        var loss: String? = null
        request { c ->
            try {
                inbox = c.inbox(r)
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
        request { c ->
            val record = c.pauseTask(terminal)
            if (paused.none { it.terminal.id == terminal }) paused = paused + record
            terminals = terminals.filter { it.id != terminal }
        }
    }

    /**
     * Tells the host the user opened a Task, so every device's Recent shows it (ADR 0106). Its
     * `changed` or `paused` notification updates the lists. A host before it refuses the request;
     * that only leaves Recent empty, so the failure is dropped on purpose.
     */
    fun opened(terminal: String) {
        val c = client ?: return
        val isTask = terminals.any { it.id == terminal && it.isTask } || paused.any { it.terminal.id == terminal }
        if (isTask) scope.launch { runCatching { c.opened(terminal) } }
    }

    /** Runs a paused Task's agent again; the new agent, or null with [requestError] set. */
    suspend fun resumePaused(terminal: String): Terminal? {
        var started: Terminal? = null
        request { c ->
            val (t, _) = c.resumeTask(terminal)
            paused = paused.filter { it.terminal.id != terminal }
            if (terminals.none { it.id == t.id }) terminals = terminals + t
            started = t
        }
        return started
    }

    /**
     * Runs a Task's agent again with Claude in Chrome on or off, keeping its conversation (ADR 0107).
     * Its items move to the new agent. The new agent, or null with [requestError] set.
     */
    suspend fun restartTask(terminal: String, chrome: Boolean): Terminal? {
        var started: Terminal? = null
        request { c ->
            val (t, _) = c.restartTask(terminal, chrome)
            paused = paused.filter { it.terminal.id != terminal }
            terminals = terminals.filter { it.id != terminal && it.id != t.id } + t
            started = t
        }
        return started
    }

    /** Runs a Failed item's Routine or Task again; true when it did. */
    suspend fun retry(item: String): Boolean {
        var ok = false
        request { c ->
            inbox = c.inbox(V2Request.InboxRetry(item))
            c.routines().let { (list, problems) -> routines = list; routineProblems = problems }
            ok = true
        }
        return ok
    }

    suspend fun workspaces(): List<Workspace>? {
        var list: List<Workspace>? = null
        request { list = it.workspaces() }
        list?.let {
            workspaceList = it
            workspaceAgents = agentsOf(it)
        }
        return list
    }

    /** The disk use of Task places and leftovers (ADR 0102); a `du` on the host, so only on request. */
    suspend fun disk(): List<DiskRow>? {
        var rows: List<DiskRow>? = null
        request { rows = it.disk() }
        return rows
    }

    /** A screen that shows the host's resources appeared; pair with [unwatchHost]. */
    fun watchHost() {
        hostWatchers += 1
        val c = client
        if (hostWatchers == 1 && c != null) scope.launch { startHostWatch(c) }
    }

    fun unwatchHost() {
        hostWatchers = maxOf(0, hostWatchers - 1)
        val c = client
        if (hostWatchers == 0 && c != null) {
            scope.launch {
                try {
                    c.hostUnwatch()
                } catch (e: CancellationException) {
                    throw e
                } catch (e: Exception) {
                    // The watch ends with the connection anyway.
                    hostError = describe(e)
                }
            }
        }
    }

    private suspend fun startHostWatch(c: V2Client) {
        try {
            c.hostWatch()
            hostError = null
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            hostError = describe(e)
        }
    }

    /** The host's settings (ADR 0074) over this window's connection. */
    val settingsHost: SettingsHost = object : SettingsHost {
        override suspend fun settings() = connected().settings()
        override suspend fun settingsUpdate(revision: String, ops: List<SettingsOp>) = connected().settingsUpdate(revision, ops)
    }

    private fun connected(): V2Client = client ?: throw IllegalStateException("Not connected.")

    /** Each subscription with the limits its agents last reported (ADR 0103), as [loadPlanUsage] last read them. */
    var planUsage: List<SubscriptionUsage> by mutableStateOf(emptyList())
        private set

    /** Today's tokens by Workspace and Task (ADR 0103 §6); null from a host without `token-usage`. */
    var tokenUsage: TokenUsage? by mutableStateOf(null)
        private set

    /**
     * Reads [planUsage] again. A failure keeps the last copy and leaves [requestError] alone: an older host
     * refuses the request, and its screens then show "no data yet".
     */
    suspend fun loadPlanUsage() {
        val c = client ?: return
        try {
            planUsage = c.subscriptions()
        } catch (e: CancellationException) {
            throw e
        } catch (_: Exception) {
            // Kept: the screens show the last copy, or "no data yet".
        }
        try {
            tokenUsage = c.tokenUsage()
        } catch (e: CancellationException) {
            throw e
        } catch (_: Exception) {
            // An older host refuses `token-usage`: Usage then shows the limits only.
        }
    }

    /** Opens the login terminal of [subscription] (ADR 0103 §7); null with [requestError] set. */
    suspend fun startLogin(subscription: String): Terminal? {
        var started: Terminal? = null
        request { c ->
            val (t, _) = c.loginStart(subscription)
            if (terminals.none { it.id == t.id }) terminals = terminals + t
            started = t
        }
        return started
    }

    /** Starts a Task; its agent terminal, or null with [requestError] set. */
    suspend fun startTask(draft: TaskDraft): Terminal? {
        var started: Terminal? = null
        request { c ->
            val (t, _) = c.startTask(
                draft.workspace, draft.title, draft.goal, draft.places, plan = draft.plan, loop = draft.loop, bot = draft.bot, chrome = draft.chrome,
            )
            if (terminals.none { it.id == t.id }) terminals = terminals + t
            started = t
        }
        return started
    }

    /** Resume Task: starts the agent in the item's place, then marks the item Done. The agent, or null with [requestError] set. */
    suspend fun resumeTask(item: InboxItem): Terminal? {
        val draft = TaskDraft.resume(item) ?: return null
        val started = startTask(draft) ?: return null
        inboxNow(V2Request.InboxDone(item.id))
        return started
    }

    /** Applies a Bot's settings proposal (ADR 0083); true when the host took it, else [requestError] says why. */
    suspend fun applyProposal(item: InboxItem): Boolean {
        var ok = false
        request { c ->
            try {
                inbox = c.inbox(V2Request.InboxApply(item.id))
                ok = true
            } catch (e: V2Error.Refused) {
                if (e.code != CONFLICT) throw e
                requestError = "The settings changed since ${item.bot ?: "the Bot"} proposed this. Ask it again."
            }
        }
        return ok
    }

    /** The Bots of [workspace] from the host's settings; empty when they cannot be read. Never sets [requestError]. */
    suspend fun botNames(workspace: String): List<String> {
        val c = client ?: return emptyList()
        return try {
            c.settings().workspaces.firstOrNull { it.name == workspace }?.bots.orEmpty().map { it.name }
        } catch (e: CancellationException) {
            throw e
        } catch (_: Exception) {
            emptyList()
        }
    }

    fun refreshRoutines() = scope.launch {
        request { it.routines().let { (list, problems) -> routines = list; routineProblems = problems } }
    }

    // Chat

    /** Follows the conversation of a Task's agent; it stays in [chats] until [closeChat]. */
    suspend fun openChat(terminal: String): Int? {
        var opened: Int? = null
        request {
            val (n, update) = it.chatOpen(terminal)
            chats = chats + (n to update.appliedTo(emptyList()))
            update.prompt?.let { p -> chatPrompts = chatPrompts + (n to p) }
            opened = n
        }
        return opened
    }

    /**
     * As [openChat], for an agent that may have just started: its session shows up some seconds after
     * the terminal, so "no Claude Code or Codex runs" is tried again each second before it is an error.
     */
    suspend fun openChatWhenReady(terminal: String, seconds: Int = CHAT_WAIT_SECONDS): Int? {
        repeat(seconds - 1) {
            val c = client ?: return openChat(terminal)
            try {
                val (n, update) = c.chatOpen(terminal)
                chats = chats + (n to update.appliedTo(emptyList()))
                update.prompt?.let { p -> chatPrompts = chatPrompts + (n to p) }
                return n
            } catch (e: V2Error.Refused) {
                if (NOT_STARTED !in e.message.orEmpty()) return openChat(terminal)
                delay(1.seconds)
            }
        }
        return openChat(terminal)
    }

    fun closeChat(n: Int) {
        val open = n in chats
        chats = chats - n
        chatPrompts = chatPrompts - n
        chatEnded = chatEnded - n
        if (open) scope.launch { runCatching { client?.chatClose(n) } }
    }

    /**
     * Types [text] into the terminal through the channel Focus shows it on.
     * Attaching only for this would resize the agent's terminal.
     */
    /**
     * Copies a file into the Task's working place (ADR 0081), then types its
     * path into [terminal], without Enter, for the user to send on.
     */
    fun upload(data: ByteArray, name: String, terminal: String) = scope.launch {
        if (data.size > MAX_UPLOAD) {
            requestError = "$name is larger than ${MAX_UPLOAD / 1024 / 1024} MB."
            return@launch
        }
        var path: String? = null
        request { path = it.upload(data, name, terminal) }
        path?.let { send(typedPath(it) + " ", terminal) }
    }

    fun send(text: String, terminal: String) {
        val ch = channelOf[terminal]
        if (ch == null) {
            requestError = "Show the Task's terminal to answer it."
            return
        }
        requestError = null
        input(ch, text.toByteArray())
    }

    /** Types a message and sends it: the text, then Return on its own after a pause. */
    fun sendMessage(text: String, terminal: String) {
        val ch = channelOf[terminal]
        if (ch == null) {
            requestError = "Show the Task's terminal to answer it."
            return
        }
        requestError = null
        val (body, submit) = KeyBytes.message(text)
        scope.launch {
            runCatching {
                client?.input(ch, body.toByteArray())
                delay(KeyBytes.SUBMIT_PAUSE_MS)
                client?.input(ch, submit.toByteArray())
            }
        }
    }

    // Task Loop

    /** Starts or restarts the loop of a Task's agent. */
    suspend fun startLoop(terminal: String, spec: LoopSpec, reset: Boolean) = request {
        loops = loops + (terminal to it.loopStart(terminal, spec, reset))
    }

    fun stopLoop(terminal: String) = scope.launch {
        request { loops = loops + (terminal to it.loopStop(terminal)) }
    }

    // Reader

    /** The files of [kind] in the terminal's folder; documents with HTML ones. */
    suspend fun readerList(terminal: String, kind: ReaderKind): ReaderList? {
        var list: ReaderList? = null
        request { list = it.readerList(terminal, kind, html = kind == ReaderKind.DOCS) }
        return list
    }

    /** Opens a listed file; its content stays in [readerContents] until [closeReader]. */
    suspend fun openReader(terminal: String, kind: ReaderKind, path: String, scope: DiffScope): Int? {
        var opened: Int? = null
        request {
            val (n, content) = it.readerOpen(terminal, kind, path, html = kind == ReaderKind.DOCS, scope = scope)
            readerContents = readerContents + (n to content)
            opened = n
        }
        return opened
    }

    fun closeReader(n: Int) {
        val open = n in readerContents
        readerContents = readerContents - n
        readerEnded = readerEnded - n
        if (open) scope.launch { runCatching { client?.readerClose(n) } }
    }

    private suspend fun request(body: suspend (V2Client) -> Unit) {
        val c = client
        if (c == null) {
            requestError = "Not connected."
            return
        }
        try {
            requestError = null
            body(c)
        } catch (e: CancellationException) {
            throw e
        } catch (e: V2Error.Refused) {
            requestError = if (e.code == "backend" && engineMissing) ENGINE_MISSING else describe(e)
        } catch (e: Exception) {
            requestError = describe(e)
        }
    }

    // Terminals (Focus)

    /** Attaches [terminal]; its events go to [sink] until [detach]. */
    suspend fun attach(terminal: String, cols: Int, rows: Int, sink: (V2Event) -> Unit): Int? {
        val c = client ?: return null
        return try {
            c.attach(terminal, cols, rows, HISTORY).also {
                sinks[it] = sink
                channelOf[terminal] = it
            }
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            requestError = describe(e)
            null
        }
    }

    fun detach(channel: Int) = scope.launch {
        sinks.remove(channel)
        channelOf.entries.removeAll { it.value == channel }
        runCatching { client?.detach(channel) }
    }

    fun input(channel: Int, bytes: ByteArray) = scope.launch { runCatching { client?.input(channel, bytes) } }

    fun resize(channel: Int, cols: Int, rows: Int) = scope.launch { client?.resize(channel, cols, rows) }

    companion object {
        /** The states in which an agent waits on the user. */
        val WAITING = setOf("blocked", "waiting")
        const val ENGINE_MISSING = "The host has no terminal engine yet. Get started on the Inbox shows how to install it."
        private const val KEY_COMMENT = "muxa-android"
        private const val HISTORY = 2000
        private const val WOULD_LOSE_WORK = "would-lose-work"
        private const val CONFLICT = "conflict"
        private const val CHAT_WAIT_SECONDS = 20

        /** A host before ADR 0104 never answers `paused-tasks`; it has no paused Task. */
        private val PAUSED_WAIT = 5.seconds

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
    }
}

/** muxa is not on the host the user is setting up (ADR 0109). */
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
