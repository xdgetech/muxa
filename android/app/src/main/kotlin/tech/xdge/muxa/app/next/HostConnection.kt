package tech.xdge.muxa.app.next

import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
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
import tech.xdge.muxa.v2.BotTakes
import tech.xdge.muxa.v2.ChatEntry
import tech.xdge.muxa.v2.ChatPrompt
import tech.xdge.muxa.v2.DemoChannel
import tech.xdge.muxa.v2.DemoContent
import tech.xdge.muxa.v2.Filing
import tech.xdge.muxa.v2.HostCheck
import tech.xdge.muxa.v2.HostInfo
import tech.xdge.muxa.v2.HostReport
import tech.xdge.muxa.v2.Inbox
import tech.xdge.muxa.v2.InboxItem
import tech.xdge.muxa.v2.LoopInfo
import tech.xdge.muxa.v2.OpenedChat
import tech.xdge.muxa.v2.Paused
import tech.xdge.muxa.v2.ReaderContent
import tech.xdge.muxa.v2.Routine
import tech.xdge.muxa.v2.RoutineProblem
import tech.xdge.muxa.v2.SubscriptionUsage
import tech.xdge.muxa.v2.Terminal
import tech.xdge.muxa.v2.TokenUsage
import tech.xdge.muxa.v2.V2Client
import tech.xdge.muxa.v2.V2Event
import tech.xdge.muxa.v2.WorkThread
import tech.xdge.muxa.v2.Workspace
import tech.xdge.muxa.v2.WorkspaceBot
import kotlin.time.Duration.Companion.seconds

/**
 * One host's connection (ADR 0109): the client, resumed after a network change or a return from the
 * background, and what the host reported, with the host's own ids. Every window shares it.
 * Its state is read on the main thread; [scope] runs there.
 */
class HostConnection internal constructor(
    /** The saved host's id, or a demo's fixed key. */
    val key: String,
    /** This process's number for the host; it qualifies the host's ids ([HostIds]). */
    val ordinal: Int,
    private val scope: CoroutineScope,
    private val hosts: HostStore,
    private val keys: ClientKeyStore,
    private val clientName: String,
    /** The in-app server's content for a demo host; null for a saved host. */
    val demo: DemoContent?,
    private val handles: Handles,
    /** Null when [HostInfo] is new; else the title of the connection that already reaches that host. */
    private val claim: (HostConnection, HostInfo) -> String?,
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
        internal set

    /** Who the host says it is, from `welcome`; null from an older host. */
    var info: HostInfo? by mutableStateOf(null)
        private set

    /** When the host's lists were last current, ms; the dimmed rows of a host not connected say "as of". */
    var asOf: Long? by mutableStateOf(null)
        private set

    /** A host key the user has not trusted yet; [trust] pins it. */
    var untrustedKey: HostKey? by mutableStateOf(null)
        private set

    /** Logging in with the password to add this device's key. */
    var addingKey by mutableStateOf(false)
        private set

    var inbox by mutableStateOf(Inbox.EMPTY)
        internal set
    var terminals by mutableStateOf(emptyList<Terminal>())
        internal set

    /** The paused Tasks (ADR 0104), oldest first. */
    var paused by mutableStateOf(emptyList<Paused>())
        internal set
    /** The host's Threads (ADR 0123), the newest first; empty on an older host. */
    var threads by mutableStateOf(emptyList<WorkThread>())
        internal set

    /** What each Workspace Bot did last (ADR 0124); null on a host without them. */
    /** What goes with a message to a Workspace Bot. */
    var botTakes by mutableStateOf(BotTakes.NOTHING)
    var workspaceBots by mutableStateOf<List<WorkspaceBot>?>(null)
        internal set

    /** The messages without a place (ADR 0128), the oldest first; null on a host that finds none. */
    var filings by mutableStateOf<List<Filing>?>(null)
        internal set

    /** Counts the changes: a new log entry leaves [threads] equal. */
    var threadsChanged by mutableIntStateOf(0)
        private set
    var routines by mutableStateOf(emptyList<Routine>())
        internal set
    var routineProblems by mutableStateOf(emptyList<RoutineProblem>())
        internal set

    /** Each Workspace's agent program by its name, as `workspaces` reports it; it decides who offers Claude in Chrome. */
    var workspaceAgents by mutableStateOf(emptyMap<String, String?>())
        internal set

    /** Task Loops by agent terminal. */
    var loops by mutableStateOf(emptyMap<String, LoopInfo>())
        internal set

    /** Followed conversations by app-wide chat handle. */
    var chats by mutableStateOf(emptyMap<Int, List<ChatEntry>>())
        internal set
    var chatPrompts by mutableStateOf(emptyMap<Int, ChatPrompt>())
        internal set

    /** The chats whose host gives their images (ADR 0151). */
    private val withImages = mutableSetOf<Int>()

    /** Why a chat ended, until it is closed. */
    var chatEnded by mutableStateOf(emptyMap<Int, String>())
        internal set

    /** Open Reader files by app-wide reader handle, as the server last sent them. */
    var readerContents by mutableStateOf(emptyMap<Int, ReaderContent>())
        internal set

    /** Why a Reader file ended, by reader handle, until it is closed. */
    var readerEnded by mutableStateOf(emptyMap<Int, String>())
        internal set

    /** The host's resources as last reported (ADR 0105), while some screen watches them. */
    var hostReport: HostReport? by mutableStateOf(null)
        private set

    /** Why the host sends no report, such as an older host; null while it does. */
    var hostError: String? by mutableStateOf(null)
        private set

    /** Each subscription with the limits its agents last reported (ADR 0103). */
    var planUsage: List<SubscriptionUsage> by mutableStateOf(emptyList())
        internal set

    /** Today's tokens by Workspace and Task (ADR 0103 §6); null from a host without `token-usage`. */
    var tokenUsage: TokenUsage? by mutableStateOf(null)
        internal set

    /** The title of the connection that already reaches this host; this one then stays closed. */
    var sameAs: String? by mutableStateOf(null)
        private set

    /** The Workspaces as `workspaces` last answered. */
    var workspaceList: List<Workspace> by mutableStateOf(emptyList())
        internal set

    /** The host has no terminal engine: `welcome` came without a backend, and only the host check and Settings answer (ADR 0111). */
    var engineMissing by mutableStateOf(false)
        private set

    /** Get started (ADR 0111): open on a host without a Workspace or a terminal engine, until the first Task starts or the user closes it. */
    var getStarted by mutableStateOf(false)

    /** The host check Get started shows; the first connection's probe sets it until the host answers. */
    var hostCheck: HostCheck? by mutableStateOf(null)
        private set

    /** muxa is not on this host, found while setting it up: the install sheet. */
    var installNeeded: InstallNeeded? by mutableStateOf(null)
        private set

    /** The password of that setup, kept only while the install sheet is open. */
    private var installPassword: String? = null

    /** Why the lists could not be read after connecting; null when they were. */
    var reloadError: String? by mutableStateOf(null)
        private set

    val isConnected: Boolean get() = link == Link.Connected

    /** The saved host; null for a demo. */
    val savedHost: Host? get() = hosts.host(key)

    val title: String get() = savedHost?.title ?: info?.name ?: DEMO_TITLE

    /** The short label rows show while several hosts are connected (ADR 0109 §5). */
    val mark: String get() = savedHost?.markText ?: Host.shortMark(title)

    internal var client: V2Client? = null
        private set

    /** The channel each shown terminal is attached on, both raw, for Chat's input. */
    internal val channelOf = mutableMapOf<String, Int>()

    private var resume = V2Client.State()
    private var events: Job? = null
    private var retry: Job? = null
    private var hostWatchers = 0

    /** The password of a key setup that waits for the user to trust the host key. */
    private var setUpAfterTrust: String? = null

    /** Closed by the user, or a second way to a host already connected: it does not connect again. */
    private var closed = false

    // Raw numbers of the wire and the app-wide handles the views hold, both ways.
    private val sinks = TerminalSinks()
    private val rawChannel = mutableMapOf<Int, Int>()
    private val chatHandle = mutableMapOf<Int, Int>()
    private val rawChat = mutableMapOf<Int, Int>()
    private val readerHandle = mutableMapOf<Int, Int>()
    private val rawReader = mutableMapOf<Int, Int>()

    fun qualify(id: String): String = HostIds.qualify(id, ordinal)

    /** The lists with qualified ids. A host not connected keeps its rows, without its agents' states. */
    val qTerminals: List<Terminal> by derivedStateOf {
        val live = isConnected
        if (ordinal == 0 && live) terminals else terminals.map { it.copy(id = qualify(it.id), status = if (live) it.status else null) }
    }
    val qPaused: List<Paused> by derivedStateOf {
        if (ordinal == 0) paused else paused.map { it.copy(terminal = it.terminal.copy(id = qualify(it.terminal.id))) }
    }
    val qLoops: Map<String, LoopInfo> by derivedStateOf {
        if (ordinal == 0) loops else loops.values.associate { qualify(it.terminal) to it.copy(terminal = qualify(it.terminal)) }
    }
    val qInbox: Inbox by derivedStateOf {
        if (ordinal == 0) {
            inbox
        } else {
            val q = { i: InboxItem -> i.copy(id = qualify(i.id), terminal = i.terminal?.let(::qualify), thread = i.thread?.let(::qualify)) }
            inbox.copy(items = inbox.items.map(q), done = inbox.done.map(q))
        }
    }

    /** Every live agent waiting on the user; none while not connected, since their state is not known. */
    val needsYou: List<Terminal> get() = qTerminals.filter { it.live && it.isAgent && it.status?.state in NextModel.WAITING }

    // Connecting

    suspend fun connect() {
        closed = false
        // Set before the first suspension, so a second resume at the same time leaves it alone.
        link = Link.Connecting
        val content = demo
        if (content != null) return open { DemoChannel(content) }
        val host = hosts.host(key) ?: return run { link = Link.Failed("This host is no longer saved.") }
        open { SshExec.connect(host.target, keys.loadOrCreate(), host.target.command + " connect") }
    }

    /** Pins the presented host key, then goes on with what it stopped. */
    suspend fun trust() {
        val key = untrustedKey ?: return
        val host = savedHost ?: return
        hosts.upsert(host.copy(target = host.target.copy(hostKey = key)))
        untrustedKey = null
        val password = setUpAfterTrust
        setUpAfterTrust = null
        if (password != null) setUpKey(password) else connect()
    }

    fun cancelTrust() {
        untrustedKey = null
        setUpAfterTrust = null
        link = Link.Offline
    }

    /**
     * Logs in with the password to find the bridge and check the host, adds this device's key
     * restricted to the bridge it found, then connects. The password is not kept, except while the
     * install sheet is open.
     */
    suspend fun setUpKey(password: String) {
        var host = savedHost ?: return
        addingKey = true
        try {
            // A command the user typed is theirs; the default one is found.
            if (host.target.command == SshTarget.DEFAULT_COMMAND) {
                val probe = FirstLogin.probe(host.target, password)
                val bridge = probe.bridge
                if (bridge == null) {
                    installPassword = password
                    installNeeded = InstallNeeded(key, host.title)
                    link = Link.Failed(notInstalled(host.title))
                    return
                }
                if (!FirstLogin.isPlainPath(bridge)) {
                    link = Link.Failed(
                        "muxa is at $bridge on ${host.title}. A path with spaces or symbols cannot go into this device's key. Install it into ~/.local/bin.",
                    )
                    return
                }
                hostCheck = HostCheck.decode(probe.report)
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
            link = Link.Failed(NextModel.describe(e))
            return
        } finally {
            addingKey = false
        }
        closeInstall()
        connect()
    }

    /** "Install for me": runs muxa's install line on the host, then checks again. */
    suspend fun installForMe() {
        val sheet = installNeeded ?: return
        val password = installPassword ?: return
        val host = savedHost ?: return
        installNeeded = sheet.copy(running = true, stopped = null)
        try {
            FirstLogin.install(host.target, password)
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            installNeeded = sheet.copy(running = false, stopped = NextModel.describe(e))
            return
        }
        setUpAgain(sheet, password, "The install finished, but muxa is still not found on ${host.title}.")
    }

    /** "Check again", after the user installed muxa by hand. */
    suspend fun checkInstallAgain() {
        val sheet = installNeeded ?: return
        val password = installPassword ?: return
        setUpAgain(sheet, password, "muxa is still not found on ${sheet.host}.")
    }

    /** Sets the host up again; a sheet still open says why. */
    private suspend fun setUpAgain(sheet: InstallNeeded, password: String, notFound: String) {
        setUpKey(password)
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

    /** The user closed it: it stays closed, and its state goes. */
    suspend fun close() {
        closed = true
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
        if (client != null || link == Link.Connecting || closed || untrustedKey != null) return
        connect()
    }

    private suspend fun open(channel: suspend () -> ByteChannel) {
        retry?.cancel()
        drop()
        link = Link.Connecting
        try {
            val c = V2Client.open(channel(), clientName, resume)
            val same = c.host?.let { claim(this, it) }
            if (same != null) {
                // ADR 0109: one connection per host, whichever way it is reached.
                c.close()
                closed = true
                sameAs = same
                link = Link.Failed("This is the same host as $same.")
                return
            }
            info = c.host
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
            link = Link.Failed(NextModel.describe(e))
        }
    }

    private fun listen(c: V2Client) {
        events = scope.launch {
            for (e in c.events) handle(e, c)
        }
    }

    private suspend fun handle(e: V2Event, c: V2Client) {
        asOf = System.currentTimeMillis()
        when (e) {
            is V2Event.InboxChanged -> inbox = e.inbox
            is V2Event.Changed -> {
                val at = terminals.indexOfFirst { it.id == e.terminal.id }
                terminals = if (at < 0) terminals + e.terminal else terminals.toMutableList().also { it[at] = e.terminal }
            }
            is V2Event.Removed -> terminals = terminals.filter { it.id != e.terminal }
            V2Event.Resync -> terminals = runCatching { c.terminals() }.getOrDefault(terminals)
            is V2Event.Output -> sinks.send(e.channel, e)
            is V2Event.Paint -> sinks.send(e.channel, e)
            is V2Event.Closed -> sinks.send(e.channel, e)
            is V2Event.Chat -> chatHandle[e.chat]?.let { h ->
                chats[h]?.let { entries ->
                    chats = chats + (h to e.update.appliedTo(entries))
                    chatPrompts = e.update.prompt?.let { chatPrompts + (h to it) } ?: (chatPrompts - h)
                }
            }
            is V2Event.ChatEnded -> chatHandle[e.chat]?.let { h ->
                chats = chats - h
                chatPrompts = chatPrompts - h
                chatEnded = chatEnded + (h to e.reason)
            }
            is V2Event.Loops -> loops = e.loops.associateBy { it.terminal }
            is V2Event.Host -> hostReport = e.report
            is V2Event.PausedChanged -> paused = e.paused
            is V2Event.ThreadsChanged -> {
                threads = e.threads
                threadsChanged++
            }
            is V2Event.WorkspaceBotsChanged -> workspaceBots = e.bots
            is V2Event.FilingsChanged -> filings = e.filings
            is V2Event.Reader -> readerHandle[e.reader]?.let { h ->
                if (h in readerContents) readerContents = readerContents + (h to e.content)
            }
            is V2Event.ReaderEnded -> readerHandle[e.reader]?.let { h ->
                readerContents = readerContents - h
                readerEnded = readerEnded + (h to e.reason)
            }
            is V2Event.Lost -> lost(e.reason, c)
        }
    }

    private suspend fun lost(reason: String, c: V2Client) {
        // The server closes chats and Reader files with the connection.
        chatEnded = chatEnded + chats.keys.associateWith { "The connection was lost. Open the chat again." }
        chats = emptyMap()
        chatPrompts = emptyMap()
        readerEnded = readerEnded + readerContents.keys.associateWith { "The connection was lost. Open the file again." }
        readerContents = emptyMap()
        forgetNumbers(chatHandle, rawChat)
        forgetNumbers(readerHandle, rawReader)
        resume = c.state()
        client = null
        link = Link.Reconnecting(reason)
        reconnectSoon()
    }

    /** The server's numbers are gone; the handles stay until the views close them, for their ended text. */
    private fun forgetNumbers(byRaw: MutableMap<Int, Int>, byHandle: MutableMap<Int, Int>) {
        byRaw.clear()
        byHandle.clear()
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

    private suspend fun reload() {
        val c = client ?: return
        if (engineMissing) {
            // Terminals, the Inbox and Routines need the engine; Workspaces do not.
            workspaceList = runCatching { c.workspaces() }.getOrDefault(emptyList())
            return
        }
        try {
            inbox = c.inbox()
            terminals = c.terminals()
            c.routines().let { (r, p) -> routines = r; routineProblems = p }
            loops = c.loops().associateBy { it.terminal }
            // A watch ends with its connection.
            if (hostWatchers > 0) startHostWatch(c)
            paused = c.pausedTasks(PAUSED_WAIT) ?: emptyList()
            // On its own: a host before ADR 0123 never answers, and the lists below must not wait for it.
            scope.launch {
                threads = runCatching { c.threads(PAUSED_WAIT) }.getOrNull() ?: emptyList()
                threadsChanged++
                val bots = runCatching { c.workspaceBotList(PAUSED_WAIT) }.getOrNull()
                workspaceBots = bots?.first
                botTakes = bots?.second ?: BotTakes.NOTHING
                filings = runCatching { c.filings(PAUSED_WAIT) }.getOrNull()
            }
            workspaceList = c.workspaces()
            workspaceAgents = agentsOf(workspaceList)
            asOf = System.currentTimeMillis()
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            // The lists stay as they were; the next event or resume reads them again.
            reloadError = NextModel.describe(e)
            return
        }
        reloadError = null
    }

    internal fun agentsOf(list: List<Workspace>) = list.associate { it.name to it.agent }

    // Get started (ADR 0111)

    private suspend fun openGetStartedIfNeeded() {
        if (!engineMissing && workspaceList.isNotEmpty()) return
        getStarted = true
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

    private suspend fun drop() {
        events?.cancel()
        client?.let {
            resume = it.state()
            it.close()
        }
        client = null
    }

    // Host resources

    /** A screen that shows this host's resources appeared; pair with [unwatchHost]. */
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
                    hostError = NextModel.describe(e)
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
            hostError = NextModel.describe(e)
        }
    }

    // Channels, chats and Reader files: the views hold app-wide handles.

    /** Attaches the raw [terminal]; its events go to [sink], with the handle, until [detach]. */
    internal suspend fun attach(c: V2Client, terminal: String, cols: Int, rows: Int, history: Int, sink: (V2Event) -> Unit): Int {
        val h = handles.take(this)
        try {
            sinks.attach({ c.attach(terminal, cols, rows, history) }) { raw ->
                rawChannel[h] = raw
                channelOf[terminal] = raw
                val renumbered: (V2Event) -> Unit = { e -> sink(e.onChannel(h)) }
                renumbered
            }
        } catch (e: Exception) {
            handles.release(h)
            throw e
        }
        return h
    }

    fun detach(handle: Int) {
        val raw = rawChannel.remove(handle) ?: return
        handles.release(handle)
        sinks.remove(raw)
        channelOf.entries.removeAll { it.value == raw }
        scope.launch { runCatching { client?.detach(raw) } }
    }

    fun input(handle: Int, bytes: ByteArray) {
        val raw = rawChannel[handle] ?: return
        scope.launch { runCatching { client?.input(raw, bytes) } }
    }

    fun resize(handle: Int, cols: Int, rows: Int) {
        val raw = rawChannel[handle] ?: return
        scope.launch { runCatching { client?.resize(raw, cols, rows) } }
    }

    internal fun chatOpened(opened: OpenedChat): Int = handles.take(this).also {
        chatHandle[opened.chat] = it
        rawChat[it] = opened.chat
        if (opened.images) withImages += it
        chats = chats + (it to opened.update.appliedTo(emptyList()))
        opened.update.prompt?.let { p -> chatPrompts = chatPrompts + (it to p) }
    }

    /** An image that the conversation names (ADR 0151); a failure says why. */
    suspend fun chatImage(handle: Int, path: String): ReaderContent {
        val raw = rawChat[handle]
        val c = client
        if (raw == null || c == null) error("Not connected.")
        check(handle in withImages) { "Update muxa on the host to see images in Chat." }
        return c.chatImage(raw, path)
    }

    fun closeChat(handle: Int) {
        val open = handle in chats
        chats = chats - handle
        chatPrompts = chatPrompts - handle
        chatEnded = chatEnded - handle
        withImages -= handle
        handles.release(handle)
        val raw = rawChat.remove(handle) ?: return
        chatHandle.remove(raw)
        if (open) scope.launch { runCatching { client?.chatClose(raw) } }
    }

    internal fun readerOpened(raw: Int): Int = handles.take(this).also {
        readerHandle[raw] = it
        rawReader[it] = raw
    }

    fun closeReader(handle: Int) {
        val open = handle in readerContents
        readerContents = readerContents - handle
        readerEnded = readerEnded - handle
        handles.release(handle)
        val raw = rawReader.remove(handle) ?: return
        readerHandle.remove(raw)
        if (open) scope.launch { runCatching { client?.readerClose(raw) } }
    }

    companion object {
        private const val KEY_COMMENT = "muxa-android"
        private const val DEMO_TITLE = "Demo"

        /** A host before ADR 0104 never answers `paused-tasks`; it has no paused Task. */
        private val PAUSED_WAIT = 5.seconds
    }
}

/** App-wide numbers for channels, chats and Reader files, and the connection each belongs to. Main thread only. */
class Handles {
    private var next = 1
    private val owners = mutableMapOf<Int, HostConnection>()

    fun take(owner: HostConnection): Int = next++.also { owners[it] = owner }

    fun owner(handle: Int): HostConnection? = owners[handle]

    fun release(handle: Int) {
        owners.remove(handle)
    }
}

/** A terminal's event with the app-wide [handle] in place of the host's channel number. */
private fun V2Event.onChannel(handle: Int): V2Event = when (this) {
    is V2Event.Output -> V2Event.Output(handle, bytes)
    is V2Event.Paint -> V2Event.Paint(handle)
    is V2Event.Closed -> V2Event.Closed(handle, exit)
    else -> this
}
