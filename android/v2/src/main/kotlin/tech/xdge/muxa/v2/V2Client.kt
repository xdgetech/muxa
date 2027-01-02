package tech.xdge.muxa.v2

import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.channels.ReceiveChannel
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withTimeoutOrNull
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonArray
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.decodeFromJsonElement
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.booleanOrNull
import kotlinx.serialization.json.longOrNull
import kotlinx.serialization.json.put
import tech.xdge.muxa.transport.ByteChannel
import tech.xdge.muxa.transport.TransportError
import kotlin.time.Duration

/**
 * A protocol v2 connection (`protocol/PROTOCOL-v2.md`). It keeps what a resume
 * needs: the token, and per channel the next output offset and the input not
 * yet acknowledged. After [V2Event.Lost], open a new client with [state].
 */
class V2Client private constructor(private val channel: ByteChannel, initial: State) {
    /** What survives a lost connection. */
    data class State(val token: String? = null, val channels: Map<Int, ChannelState> = emptyMap()) {
        /** The channels a resume asks for. */
        val openChannels: List<Int> get() = channels.keys.sorted()
    }

    /** A channel's resume bookkeeping; clients only carry it to the next [open]. */
    data class ChannelState(
        val terminal: String,
        val cols: Int,
        val rows: Int,
        /** The next output offset expected. */
        val offset: Long = 0,
        val lastSeq: Long = 0,
        val acked: Long = 0,
        val pending: List<Pair<Long, ByteArray>> = emptyList(),
    )

    private class Waiter(val reply: CompletableDeferred<JsonObject>, val attach: ChannelState?)

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)
    private val lock = Mutex()
    private val outbox = Channel<ByteArray>(Channel.UNLIMITED)
    private val out = Channel<V2Event>(Channel.UNLIMITED)
    private var st = initial
    private var nextId = 0L
    private val waiting = mutableMapOf<Long, Waiter>()
    private val hello = CompletableDeferred<JsonObject>()
    private var gone: String? = null

    val events: ReceiveChannel<V2Event> = out

    /** The channels the server resumed, from `welcome`. */
    var resumed: List<Int> = emptyList()
        private set
    /** The terminal server; null when the host has none, and only the host check and Settings work (ADR 0111). */
    var backend: String? = null
        private set

    /** Which host this is, from `welcome`; null from a server without an identity. */
    var host: HostInfo? = null
        private set

    /** What a new client needs to resume this one. */
    suspend fun state(): State = lock.withLock { st }

    private suspend fun start(name: String) {
        scope.launch {
            try {
                for (bytes in outbox) channel.send(bytes)
            } catch (e: Exception) {
                lost("cannot write: ${e.message}")
            }
        }
        scope.launch {
            val reader = FrameReader()
            try {
                for (chunk in channel.bytes) reader.push(chunk).forEach { handle(it) }
                lost("the connection closed")
            } catch (e: Exception) {
                lost(e.message ?: e.toString(), e as? TransportError)
            }
        }
        val resume: JsonElement = st.token?.let { token ->
            buildJsonObject {
                put("token", token)
                put("channels", buildJsonArray {
                    st.channels.forEach { (n, ch) ->
                        add(buildJsonObject {
                            put("channel", n); put("terminal", ch.terminal); put("offset", ch.offset)
                            put("input_seq", ch.acked); put("cols", ch.cols); put("rows", ch.rows)
                        })
                    }
                })
            }
        } ?: JsonNull
        val msg = buildJsonObject {
            put("type", "hello"); put("version", 2); put("client", name); put("resume", resume)
        }
        send(Frame.control(msg.toString()))
        hello.await()
    }

    suspend fun close() {
        outbox.close()
        out.close()
        channel.close()
        scope.cancel()
    }

    // Requests

    private suspend fun request(r: V2Request, attach: ChannelState? = null): JsonObject = enqueue(r, attach).second.reply.await()

    /** As [request], or null when no reply came [within]; the request is then forgotten. */
    private suspend fun requestWithin(r: V2Request, within: Duration): JsonObject? {
        val (id, waiter) = enqueue(r, null)
        return withTimeoutOrNull(within) { waiter.reply.await() } ?: run {
            lock.withLock { waiting.remove(id) }
            null
        }
    }

    private suspend fun enqueue(r: V2Request, attach: ChannelState?): Pair<Long, Waiter> = lock.withLock {
        gone?.let { throw V2Error.Lost(it) }
        nextId += 1
        val w = Waiter(CompletableDeferred(), attach)
        waiting[nextId] = w
        send(Frame.control(r.json(nextId).toString()))
        nextId to w
    }

    suspend fun terminals(): List<Terminal> = field("terminals", request(V2Request.Terminals))

    /** Attaches and returns the channel. A `paint` and the screen follow. */
    suspend fun attach(terminal: String, cols: Int, rows: Int, history: Int = 0): Int =
        field("channel", request(V2Request.Attach(terminal, cols, rows, history), ChannelState(terminal, cols, rows)))

    suspend fun detach(channel: Int) {
        request(V2Request.Detach(channel))
        lock.withLock { st = st.copy(channels = st.channels - channel) }
    }

    /** The Task's agent terminal, and whether it was already running. */
    suspend fun startTask(
        workspace: String,
        title: String,
        goal: String? = null,
        places: List<PlaceSpec> = emptyList(),
        connections: List<String> = emptyList(),
        mcp: List<String> = emptyList(),
        plan: Boolean = false,
        loop: LoopSpec? = null,
        bot: String? = null,
        chrome: Boolean = false,
        agent: String? = null,
        thread: String? = null,
        project: String? = null,
    ): Pair<Terminal, Boolean> {
        val reply = request(V2Request.StartTask(workspace, title, goal, places, connections, mcp, plan, loop, bot, chrome, agent, thread, project))
        return field<Terminal>("terminal", reply) to field<Boolean>("existing", reply)
    }

    /** The login terminal of [subscription] (ADR 0103 §7), and whether it was open already. */
    suspend fun loginStart(subscription: String): Pair<Terminal, Boolean> {
        val reply = request(V2Request.LoginStart(subscription))
        return field<Terminal>("terminal", reply) to field<Boolean>("existing", reply)
    }

    /** A new shell beside the Task's agent [terminal]; refused with `conflict` when it has 3. */
    suspend fun taskShell(terminal: String): Terminal = field("terminal", request(V2Request.TaskShell(terminal)))

    /** Copies a file into the Task's working place; the path there, relative to it. */
    suspend fun upload(data: ByteArray, name: String, terminal: String): String =
        field("path", request(V2Request.Upload(terminal, name, data)))

    /** Ends a Task's shell and removes its terminal. */
    suspend fun closeTerminal(terminal: String) {
        request(V2Request.CloseTerminal(terminal))
    }

    // Paused Tasks (ADR 0104)

    /** Pauses the Task of the agent [terminal]; pausing a paused Task again changes nothing. */
    suspend fun pauseTask(terminal: String): Paused = field("paused", request(V2Request.PauseTask(terminal)))

    /** The agent that runs the paused Task [terminal] again, and whether it was already running. */
    suspend fun resumeTask(terminal: String): Pair<Terminal, Boolean> {
        val reply = request(V2Request.ResumeTask(terminal))
        return field<Terminal>("terminal", reply) to field<Boolean>("existing", reply)
    }

    /** The Task's agent [terminal] run again with Claude in Chrome on or off (ADR 0107); its items move to the new agent. */
    suspend fun restartTask(terminal: String, chrome: Boolean): Pair<Terminal, Boolean> {
        val reply = request(V2Request.RestartTask(terminal, chrome))
        return field<Terminal>("terminal", reply) to field<Boolean>("existing", reply)
    }

    /** Every Thread, the newest first; null when no reply came [within]: a host before ADR 0123. */
    suspend fun threads(within: Duration): List<WorkThread>? =
        requestWithin(V2Request.Threads, within)?.let { field("threads", it) }

    suspend fun thread(id: String): ThreadRecord {
        val reply = request(V2Request.Thread(id))
        return ThreadRecord(field("thread", reply), field("log", reply), if ("outputs" in reply) field("outputs", reply) else emptyList())
    }

    /** A file that a review in the Thread named, also after its Task closed (ADR 0132). */
    suspend fun threadOutput(thread: String, terminal: String, path: String): ReaderContent =
        field("content", request(V2Request.ThreadOutput(thread, terminal, path)))

    /** Gives [text] to the Workspace's Bot; its agent, which starts with the first message (ADR 0124). */
    suspend fun workspaceMessage(text: String, workspace: String, thread: String? = null, project: String? = null, images: List<String> = emptyList()): Terminal =
        field("terminal", request(V2Request.WorkspaceMessage(workspace, text, thread, project, images)))

    /**
     * The user saw the Bot's answer to what they wrote in the [thread], the [project], or neither.
     * Only for a host that sends `talks` (ADR 0141): an older one never answers.
     */
    suspend fun workspaceRead(workspace: String, project: String? = null, thread: String? = null) {
        request(V2Request.WorkspaceRead(workspace, project, thread))
    }

    /** Keeps an image on the host for a message to a Workspace Bot (ADR 0134); its name for the message. */
    suspend fun messageImage(data: ByteArray, name: String): String = field("image", request(V2Request.MessageImage(name, data)))

    /** Gives [text] to the host, which finds the Workspace whose Bot gets it (ADR 0128). */
    suspend fun fileMessage(text: String, images: List<String> = emptyList()): Filing =
        field("filing", request(V2Request.MessageFile(text, images)))

    /** The messages without a place, the oldest first; null from a host that does not answer [within]. */
    suspend fun filings(within: Duration): List<Filing>? = requestWithin(V2Request.Filings, within)?.let { field("filings", it) }

    /** The user picked the place of a message that was not sent. */
    suspend fun sendFiling(id: String, place: FilingPlace): Filing = field("filing", request(V2Request.FilingSend(id, place)))

    suspend fun dropFiling(id: String) {
        request(V2Request.FilingDrop(id))
    }

    /** What each Workspace Bot did last; null when no reply came [within]: a host before ADR 0124. */
    suspend fun workspaceBots(within: Duration): List<WorkspaceBot>? = workspaceBotList(within)?.first

    /** The same, and what a message to a Bot takes; an older host leaves the fields out. */
    suspend fun workspaceBotList(within: Duration): Pair<List<WorkspaceBot>, BotTakes>? = requestWithin(V2Request.WorkspaceBots, within)?.let {
        fun says(name: String) = name in it && field<Boolean>(name, it)
        val takes = if (says("files")) BotTakes.FILES else if (says("images")) BotTakes.IMAGES else BotTakes.NOTHING
        field<List<WorkspaceBot>>("bots", it) to takes
    }

    /** Starts the Thread's plan as [revision] shows it, or lets one that asks go on. */
    suspend fun approvePlan(thread: String, revision: Int) {
        request(V2Request.PlanApprove(thread, revision))
    }

    /** Ends the Thread's plan; its running Tasks stay. */
    suspend fun stopPlan(thread: String) {
        request(V2Request.PlanStop(thread))
    }

    /** Gives [text] to the Task's agent; the agent now, which is a new one after a pause or an end (ADR 0132). */
    suspend fun taskMessage(text: String, terminal: String): Terminal =
        field("terminal", request(V2Request.TaskMessage(terminal, text)))

    /**
     * Closes the Thread's Tasks and marks it done (ADR 0131), or opens it again.
     * Without [force], refused with `would-lose-work` while a Task works or holds work.
     */
    suspend fun setThread(id: String, done: Boolean, force: Boolean = false) {
        request(V2Request.ThreadDone(id, done, if (force) WorktreeChoice.FORCE else null))
    }

    /** Moves the Thread to [project] of its Workspace, or to none (ADR 0126). */
    suspend fun moveThread(id: String, project: String?) {
        request(V2Request.ThreadProject(id, project))
    }

    /** The paused Tasks, oldest first. */
    suspend fun pausedTasks(): List<Paused> = field("paused", request(V2Request.PausedTasks))

    /**
     * As [pausedTasks], or null when no reply came [within]: a host before ADR 0104
     * answers the unknown request with an error that carries no id.
     */
    suspend fun pausedTasks(within: Duration): List<Paused>? =
        requestWithin(V2Request.PausedTasks, within)?.let { field("paused", it) }

    /** Tells the host the user opened the Task [terminal]; a `changed` or `paused` notification follows (ADR 0106). */
    suspend fun opened(terminal: String) {
        request(V2Request.Opened(terminal))
    }

    /** Asks for `changed`, `removed`, `resync`, `inbox`, `loops` and `paused` events. */
    suspend fun watch() {
        request(V2Request.Watch)
    }

    suspend fun parseCapture(text: String, today: String): Capture = field("capture", request(V2Request.ParseCapture(text, today)))

    /** Any Inbox request; the reply is the whole Inbox. */
    suspend fun inbox(r: V2Request = V2Request.GetInbox): Inbox = field("inbox", request(r))

    /** The host's Workspaces, with what starting a Task in each may use. */
    suspend fun workspaces(): List<Workspace> = field("workspaces", request(V2Request.Workspaces))

    /** Each subscription with the limits its agents last reported (ADR 0103). An older server refuses the request. */
    suspend fun subscriptions(): List<SubscriptionUsage> = field("subscriptions", request(V2Request.Subscriptions))

    /** The tokens agents used on [day] (`YYYY-MM-DD`; null for today on the host's clock). An older server refuses it. */
    suspend fun tokenUsage(day: String? = null): TokenUsage = field("token_usage", request(V2Request.TokenUsage(day)))

    /** The host's Task places, other worktrees and build folders (ADR 0102). */
    suspend fun disk(): List<DiskRow> = field("rows", request(V2Request.Disk))

    suspend fun host(): HostReport = field("host", request(V2Request.Host))

    /** What the host still needs before its first Task (ADR 0111). */
    suspend fun hostCheck(): HostCheck = field("host_check", request(V2Request.HostCheck))

    /** Sends [V2Event.Host] now and every 10 s, until [hostUnwatch] or the connection ends. */
    suspend fun hostWatch() {
        request(V2Request.HostWatch)
    }

    suspend fun hostUnwatch() {
        request(V2Request.HostUnwatch)
    }

    /** Removes rows of [disk]; a dry run unless [dryRun] is false. */
    suspend fun diskClean(paths: List<String> = emptyList(), force: Boolean = false, dryRun: Boolean = true): DiskCleaned {
        val reply = request(V2Request.DiskClean(paths, force, dryRun))
        return DiskCleaned(field("dry_run", reply), field("removed", reply), field("kept", reply))
    }

    /** The Routines, the Workspaces whose Routines could not be read, and those that turn them off. */
    suspend fun routines(): Triple<List<Routine>, List<RoutineProblem>, List<RoutinesOff>> {
        val reply = request(V2Request.Routines)
        val off = if (reply.containsKey("off")) field<List<RoutinesOff>>("off", reply) else emptyList()
        return Triple(field("routines", reply), field("problems", reply), off)
    }

    /** Runs a Routine now; [V2Error.Refused] with code `conflict` while it already runs. */
    suspend fun runRoutine(workspace: String, name: String) {
        request(V2Request.RunRoutine(workspace, name))
    }

    // Settings (ADR 0074)

    suspend fun settings(): Settings = field("settings", request(V2Request.GetSettings))

    /**
     * Applies [ops] in order, all or none, and returns the settings after them. [V2Error.Refused] with
     * `conflict` when [revision] is stale, `read-only`, or `bad-request` naming the failed op.
     */
    suspend fun settingsUpdate(revision: String, ops: List<SettingsOp>): Settings =
        field("settings", request(V2Request.SettingsUpdate(revision, ops)))

    // Reader

    /** The files of [kind] in the terminal's folder; only a Task's agent or a Routine run has one. */
    suspend fun readerList(terminal: String, kind: ReaderKind, html: Boolean = false): ReaderList =
        field("list", request(V2Request.ReaderListOf(terminal, kind, html)))

    /** Opens a listed file. [V2Event.Reader] and [V2Event.ReaderEnded] follow it until [readerClose]; a resume ends it. */
    suspend fun readerOpen(
        terminal: String,
        kind: ReaderKind,
        path: String,
        html: Boolean = false,
        scope: DiffScope = DiffScope.UNCOMMITTED,
    ): Pair<Int, ReaderContent> {
        val reply = request(V2Request.ReaderOpen(terminal, kind, path, html, scope))
        return field<Int>("reader", reply) to field<ReaderContent>("content", reply)
    }

    suspend fun readerClose(reader: Int) {
        request(V2Request.ReaderClose(reader))
    }

    /** The documents and images the Reader lists under [folder], subfolders too, as a zip (ADR 0101). Empty: all. */
    suspend fun readerFolder(terminal: String, folder: String): ByteArray {
        val zip = field<String>("zip", request(V2Request.ReaderFolder(terminal, folder)))
        return runCatching { java.util.Base64.getDecoder().decode(zip) }
            .getOrElse { throw V2Error.BadMessage("zip: not base64") }
    }

    // Chat

    /** Follows the conversation of a Task's agent: [V2Event.Chat] and [V2Event.ChatEnded] follow until [chatClose]. */
    suspend fun chatOpen(terminal: String): OpenedChat {
        val reply = request(V2Request.ChatOpen(terminal))
        return OpenedChat(field("chat", reply), field("update", reply), images = (reply["images"] as? JsonPrimitive)?.booleanOrNull == true)
    }

    /** An image that an entry names: the destination of a Markdown image, or a tool image's path (ADR 0151). */
    suspend fun chatImage(chat: Int, path: String): ReaderContent = field("content", request(V2Request.ChatImage(chat, path)))

    suspend fun chatClose(chat: Int) {
        request(V2Request.ChatClose(chat))
    }

    // Task Loop

    suspend fun loops(): List<LoopInfo> = field("loops", request(V2Request.Loops))

    /** Starts or restarts the loop of a Task's agent; [reset] counts the failed checks from 0. */
    suspend fun loopStart(terminal: String, spec: LoopSpec = LoopSpec(), reset: Boolean = false): LoopInfo =
        field("loop", request(V2Request.LoopStart(terminal, spec, reset)))

    suspend fun loopStop(terminal: String): LoopInfo = field("loop", request(V2Request.LoopStop(terminal)))

    // Terminal channels

    /** Sends input; it is kept until the server acknowledges it. */
    suspend fun input(channel: Int, bytes: ByteArray) = lock.withLock {
        val ch = st.channels[channel] ?: throw V2Error.BadMessage("no channel $channel")
        val seq = ch.lastSeq + 1
        put(channel, ch.copy(lastSeq = seq, pending = ch.pending + (seq to bytes)))
        send(Frame.withU64(channel, seq, bytes))
    }

    suspend fun resize(channel: Int, cols: Int, rows: Int) = lock.withLock {
        st.channels[channel]?.let { put(channel, it.copy(cols = cols, rows = rows)) }
        send(Frame.resize(channel, cols, rows))
    }

    // Incoming

    private suspend fun handle(frame: Frame) = lock.withLock {
        val n = frame.channel
        when {
            n == 0 && frame.kind == FrameKind.DATA -> control(frame.payload.toString(Charsets.UTF_8))
            frame.kind == FrameKind.DATA -> output(n, frame)
            frame.kind == FrameKind.ACK -> {
                val seq = frame.splitU64()?.first ?: return@withLock
                st.channels[n]?.let { ch ->
                    put(n, ch.copy(pending = ch.pending.filter { it.first > seq }, acked = maxOf(ch.acked, seq)))
                }
            }
            frame.kind == FrameKind.CLOSE -> {
                st = st.copy(channels = st.channels - n)
                val exit = runCatching { json.decodeFromString<Exit>(frame.payload.toString(Charsets.UTF_8)) }.getOrNull()
                out.trySend(V2Event.Closed(n, exit))
            }
            else -> {}
        }
    }

    private fun output(n: Int, frame: Frame) {
        val (offset, bytes) = frame.splitU64() ?: return
        val ch = st.channels[n] ?: return
        // A resume may send again bytes this client already has.
        val skip = minOf(bytes.size.toLong(), maxOf(0L, ch.offset - offset)).toInt()
        put(n, ch.copy(offset = maxOf(ch.offset, offset + bytes.size)))
        send(Frame.credit(n, bytes.size))
        if (skip < bytes.size) out.trySend(V2Event.Output(n, bytes.copyOfRange(skip, bytes.size)))
    }

    private fun control(text: String) {
        val msg = runCatching { json.parseToJsonElement(text).jsonObject }.getOrNull() ?: return
        val type = msg.str("type") ?: return
        val id = (msg["id"] as? JsonPrimitive)?.longOrNull
        when (type) {
            "welcome" -> {
                st = st.copy(token = msg.str("token"))
                backend = msg.str("backend")
                host = (msg["host"] as? JsonObject)?.let { runCatching { json.decodeFromJsonElement<HostInfo>(it) }.getOrNull() }
                resumed(msg["resumed"] as? JsonArray ?: JsonArray(emptyList()))
                hello.complete(msg)
            }
            "error" if id == null && !hello.isCompleted -> hello.completeExceptionally(refusal(msg))
            "reply", "error" -> {
                val w = id?.let { waiting.remove(it) } ?: return
                if (type == "error") return run { w.reply.completeExceptionally(refusal(msg)) }
                val n = (msg["channel"] as? JsonPrimitive)?.longOrNull?.toInt()
                if (w.attach != null && n != null) put(n, w.attach)
                w.reply.complete(msg)
            }
            "paint" -> {
                val n = (msg["channel"] as? JsonPrimitive)?.longOrNull?.toInt() ?: return
                st.channels[n]?.let { put(n, it.copy(offset = 0)) }
                out.trySend(V2Event.Paint(n))
            }
            "changed" -> runCatching { field<Terminal>("terminal", msg) }.getOrNull()?.let { out.trySend(V2Event.Changed(it)) }
            "removed" -> msg.str("terminal")?.let { out.trySend(V2Event.Removed(it)) }
            "resync" -> out.trySend(V2Event.Resync)
            "inbox" -> runCatching { field<Inbox>("inbox", msg) }.getOrNull()?.let { out.trySend(V2Event.InboxChanged(it)) }
            "chat" -> {
                val n = (msg["chat"] as? JsonPrimitive)?.longOrNull?.toInt() ?: return
                runCatching { field<ChatUpdate>("update", msg) }.getOrNull()?.let { out.trySend(V2Event.Chat(n, it)) }
            }
            "chat-ended" -> {
                val n = (msg["chat"] as? JsonPrimitive)?.longOrNull?.toInt() ?: return
                out.trySend(V2Event.ChatEnded(n, msg.str("reason") ?: ""))
            }
            "loops" -> runCatching { field<List<LoopInfo>>("loops", msg) }.getOrNull()?.let { out.trySend(V2Event.Loops(it)) }
            "host" -> runCatching { field<HostReport>("host", msg) }.getOrNull()?.let { out.trySend(V2Event.Host(it)) }
            "paused" -> runCatching { field<List<Paused>>("paused", msg) }.getOrNull()?.let { out.trySend(V2Event.PausedChanged(it)) }
            "workspace-bots" ->
                runCatching { field<List<WorkspaceBot>>("bots", msg) }.getOrNull()?.let { out.trySend(V2Event.WorkspaceBotsChanged(it)) }
            "filings" -> runCatching { field<List<Filing>>("filings", msg) }.getOrNull()?.let { out.trySend(V2Event.FilingsChanged(it)) }
            "threads" -> runCatching { field<List<WorkThread>>("threads", msg) }.getOrNull()?.let { out.trySend(V2Event.ThreadsChanged(it)) }
            "reader" -> {
                val n = (msg["reader"] as? JsonPrimitive)?.longOrNull?.toInt() ?: return
                runCatching { field<ReaderContent>("content", msg) }.getOrNull()?.let { out.trySend(V2Event.Reader(n, it)) }
            }
            "reader-ended" -> {
                val n = (msg["reader"] as? JsonPrimitive)?.longOrNull?.toInt() ?: return
                out.trySend(V2Event.ReaderEnded(n, msg.str("reason") ?: ""))
            }
        }
    }

    /** Resends input the server did not apply; ends channels it did not resume. */
    private fun resumed(listed: JsonArray) {
        val applied = listed.mapNotNull { e ->
            val o = e as? JsonObject ?: return@mapNotNull null
            val n = (o["channel"] as? JsonPrimitive)?.longOrNull?.toInt() ?: return@mapNotNull null
            n to (o["input_seq"] as? JsonPrimitive)?.longOrNull
        }.toMap()
        resumed = applied.keys.sorted()
        for (n in st.channels.keys.sorted()) {
            val ch = st.channels.getValue(n)
            if (n !in applied) {
                st = st.copy(channels = st.channels - n)
                out.trySend(V2Event.Closed(n, null))
                continue
            }
            val seq = applied[n]
            if (seq != null) {
                val left = ch.pending.filter { it.first > seq }
                put(n, ch.copy(pending = left, acked = maxOf(ch.acked, seq)))
                left.forEach { (s, b) -> send(Frame.withU64(n, s, b)) }
            } else {
                // The server cannot tell what it applied: never type twice.
                put(n, ch.copy(pending = emptyList()))
            }
        }
    }

    /** [cause] reaches [open] as itself, so a first connection can name it: the bridge missing, for one. */
    private suspend fun lost(why: String, cause: TransportError? = null) = lock.withLock {
        if (gone != null) return@withLock
        gone = why
        hello.completeExceptionally(cause ?: V2Error.Lost(why))
        waiting.values.forEach { it.reply.completeExceptionally(V2Error.Lost(why)) }
        waiting.clear()
        out.trySend(V2Event.Lost(why))
        out.close()
        outbox.close()
    }

    private fun put(n: Int, ch: ChannelState) {
        st = st.copy(channels = st.channels + (n to ch))
    }

    private fun send(frame: Frame) {
        outbox.trySend(frame.encode())
    }

    companion object {
        /** Says hello, with a resume when [state] has a token. */
        suspend fun open(channel: ByteChannel, name: String, state: State = State()): V2Client =
            V2Client(channel, state).also { it.start(name) }
    }
}

private fun JsonObject.str(key: String) = (this[key] as? JsonPrimitive)?.contentOrNull

private fun refusal(msg: JsonObject) = V2Error.Refused(msg.str("code") ?: "?", msg.str("message") ?: "")

/** [key] of a reply, decoded. */
internal inline fun <reified T> field(key: String, msg: JsonObject): T {
    val value = msg[key] ?: throw V2Error.BadMessage("no $key in the reply")
    return try {
        json.decodeFromJsonElement(value)
    } catch (e: Exception) {
        throw V2Error.BadMessage("$key: ${e.message}")
    }
}

/** The largest file `upload` takes, as the server checks it. */
const val MAX_UPLOAD = 10 * 1024 * 1024
