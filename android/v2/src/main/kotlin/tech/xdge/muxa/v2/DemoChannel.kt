package tech.xdge.muxa.v2

import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.cancel
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.channels.ReceiveChannel
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.booleanOrNull
import kotlinx.serialization.json.buildJsonArray
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.decodeFromJsonElement
import kotlinx.serialization.json.encodeToJsonElement
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.longOrNull
import kotlinx.serialization.json.put
import tech.xdge.muxa.transport.ByteChannel
import java.time.LocalDate
import java.time.format.DateTimeParseException
import kotlin.time.Duration

/**
 * Protocol v2 served in memory with fixed content, for Try the Demo, the UI
 * tests and client tests. It answers like the muxa server; a terminal echoes
 * what is typed. Capture reads only the kind, a known `#Workspace` and
 * `due today|tomorrow|YYYY-MM-DD`.
 */
class DemoChannel(content: DemoContent = DemoContent.STANDARD) : ByteChannel {
    private val out = Channel<ByteArray>(Channel.UNLIMITED)
    private val lock = Mutex()
    private val scope = CoroutineScope(Dispatchers.Default)
    private val server = DemoServer(content, ::later) { out.trySend(it.encode()) }
    private val reader = FrameReader()

    override val bytes: ReceiveChannel<ByteArray> = out

    override suspend fun send(data: ByteArray) = lock.withLock {
        try {
            reader.push(data).forEach(server::handle)
        } catch (e: FrameError) {
            out.close(e)
        }
        Unit
    }

    override suspend fun close() {
        scope.cancel()
        out.close()
    }

    private fun later(wait: Duration, act: () -> Unit) {
        scope.launch {
            delay(wait)
            lock.withLock { act() }
        }
    }
}

/** What the demo shows. [screens] holds each terminal's screen, by id. */
data class DemoContent(
    val terminals: List<Terminal>,
    val screens: Map<String, String>,
    val inbox: List<InboxItem>,
    val routines: List<Routine>,
    /** Capture knows their names as `#Workspace`. */
    val workspaces: List<Workspace>,
    /** What the Reader shows in every Task's folder, by kind. */
    val files: Map<ReaderKind, List<DemoFile>> = emptyMap(),
    /** Each Task agent's conversation, by terminal id. */
    val chats: Map<String, ChatUpdate> = emptyMap(),
    /** Review items whose Approve without force is refused with `would-lose-work`, and the message, by item id. */
    val losesWork: Map<String, String> = emptyMap(),
    /** What `settings` answers first; `settings-update` changes a copy in memory. */
    val settings: Settings = Settings("1"),
    /** How the Bots' items ended before; Done and Delete add to them. */
    val botCounts: List<BotCount> = emptyList(),
    /** Paused Tasks (ADR 0104), oldest first; their ids are not among [terminals]. */
    val paused: List<Paused> = emptyList(),
    /** What was said in a Task's Thread before the demo began, by the agent's terminal id. */
    val said: Map<String, List<ThreadEntry>> = emptyMap(),
    /** What `subscriptions` answers (ADR 0103). */
    val subscriptions: List<SubscriptionUsage> = emptyList(),
    /** What `token-usage` answers, for any day (ADR 0103 §6). */
    val tokenUsage: TokenUsage = TokenUsage(""),
    /** What `host-check` answers. A login terminal marks its agent logged in. */
    val hostCheck: HostCheck = DemoHost.check,
    /** What `welcome` names as the host (ADR 0109); null sends none, as an older host does. */
    val host: HostInfo? = null,
    /** Less than [BotTakes.FILES] is an older host. */
    val botTakes: BotTakes = BotTakes.FILES,
    /**
     * How long the Workspace Bot works on a message, which it then answers in words only.
     * Zero: it answers at once and starts or changes a Task.
     */
    val botThinks: Duration = Duration.ZERO,
    /** The images a Chat names, in base64, by path without `./`; null is a host before ADR 0151. */
    val chatImages: Map<String, String>? = emptyMap(),
    /** A Task's agent writes its answer line by line, one each time this passes. Zero: at once. */
    val writesSlowly: Duration = Duration.ZERO,
) {
    companion object {
        /**
         * Three Tasks (one waits on the user, `t5` is in Personal), a paused Task (`t9`), a shell, every Inbox kind,
         * a v1 item to resume (`d9`), and four Routines.
         * Approving `d8` needs force. The Bot `pr-watch` owns the Routine `scan` and made `d10` and `d11`; `d12` holds
         * its settings proposal. The Capture assistant suggests a Workspace, a due date and a Task for `d13`.
         */
        val STANDARD: DemoContent = standardContent()

        /** A host just set up (ADR 0111): no Workspace, Task or Inbox item, and Claude Code not logged in. */
        val EMPTY_HOST: DemoContent = DemoContent(
            terminals = emptyList(), screens = emptyMap(), inbox = emptyList(), routines = emptyList(),
            workspaces = emptyList(), hostCheck = DemoHost.emptyCheck,
        )

        /**
         * A second host, Studio (ADR 0109). Its ids collide with [STANDARD]'s on purpose (`t1`, `d1`), and one of
         * its Workspaces is also named `app`. Its Task `t2` waits on the user.
         */
        val SECOND: DemoContent = secondContent()

        /**
         * [STANDARD] with agents waiting on questions: docs-audit (`t2`) asks one whose options wrap on a phone,
         * after a long conversation, and Codex's fix-login (`t1`) asks one muxa cannot answer by key.
         */
        val ASKING: DemoContent = askingContent()

        /** [STANDARD] whose fix-login (`t1`) has a Chat with every kind of text: lists, code, a table and Japanese. */
        val CHAT_TEXT: DemoContent = chatTextContent()

        /**
         * [STANDARD] whose fix-login (`t1`) has a long Chat with images: in replies, generated, only opened, and
         * gone. Its agent answers a message line by line.
         */
        val CHAT_IMAGES: DemoContent = chatImagesContent()
    }
}

private fun askingContent(): DemoContent {
    val standard = standardContent()
    val history = listOf(ChatEntry("u0", "user", "Audit the docs and fix what is out of date.")) +
        (1..12).map { ChatEntry("a$it", "assistant", "Checked page $it of the guide. Its examples still match the current API, so it stays.") } +
        ChatEntry("a13", "assistant", "Three pages moved. The README links each of them, and the old links now return 404.") +
        ChatEntry("t:q", "tool", tool = ChatTool("AskUserQuestion", "How should I fix the README links?"))
    val question = ChatPrompt(
        "t:q", "question",
        question = "How should I fix the README links to the three pages that moved to the new documentation site last week?",
        options = listOf(
            ChatOption("Point each link at the page's new address on the documentation site", "1"),
            ChatOption("Remove the links and describe the pages in the README", "2"),
            ChatOption("Keep the old links and add redirects on the old site", "3"),
        ),
    )
    val codex = standard.chats.getValue("t1")
    val ask = ChatPrompt(
        "t:ask", "question",
        question = "**Store**\n\nWhich session store should the refresh use?\n- Redis (Recommended): Shared by every server.\n" +
            "- Memory: Lost on restart.\n\n**Timing**\n\nHow early should it refresh?\n- 60 s before expiry\n- 5 min before expiry",
        options = emptyList(),
    )
    return standard.copy(
        chats = standard.chats + mapOf(
            "t2" to ChatUpdate(reset = true, entries = history, prompt = question),
            "t1" to codex.copy(
                entries = codex.entries + ChatEntry("t:ask", "tool", tool = ChatTool("request_user_input", "Which session store should the refresh use?")),
                prompt = ask,
            ),
        ),
        // As the host does for an agent that waits (ADR 0121).
        inbox = listOf(
            InboxItem(
                "d0", ItemKind.DECIDE, "docs-audit waits on you", workspace = "app", created = 1_764_000_000,
                source = "task", terminal = "t2", waiting = true,
            ),
        ) + standard.inbox,
    )
}

/** A Reader file of the demo: its list entry and its content. */
data class DemoFile(val entry: ReaderEntry, val content: ReaderContent)

private class DemoServer(
    content: DemoContent,
    private val later: (Duration, () -> Unit) -> Unit,
    private val write: (Frame) -> Unit,
) {
    private val botThinks = content.botThinks

    /** The messages the Bot takes its time for, in order; the first is the one it works on. */
    private val thinking = ArrayDeque<Thought>()

    private class Thought(val text: String, val bot: String, val workspace: String, val project: String?, val thread: String?)

    private val terminals = content.terminals.toMutableList()
    private val screens = content.screens.toMutableMap()
    private val routines = content.routines.toMutableList()
    private val fixedWorkspaces = content.workspaces
    private val botTakes = content.botTakes
    private val chatImages = content.chatImages
    private val writesSlowly = content.writesSlowly
    private var hostCheck = content.hostCheck
    private val files = content.files
    private var nextReader = 1
    private val loops = sortedMapOf<String, LoopInfo>()
    private val chats = content.chats.toMutableMap()
    private val losesWork = content.losesWork
    private var nextChat = 1

    /** The open chats' terminals. */
    private val chatOf = mutableMapOf<Int, String>()
    private val workspaceBot = DemoWorkspaceBot()
    private val filings = DemoFilings()
    private val settings = DemoSettings(content.settings)
    private val subscriptions = content.subscriptions
    private val tokenUsage = content.tokenUsage
    private var inbox = Inbox(1, content.inbox, emptyList(), content.botCounts)
    private val paused = content.paused.toMutableList()
    private val threads = DemoThreads(content.terminals, content.paused, content.said, content.inbox, ::now)
    private val host = content.host

    /** Uploads by folder and file name, so a second one with the same name gets a number. */
    private val uploads = mutableSetOf<String>()
    private val keptImages = mutableSetOf<String>()
    private var nextItem = 100
    private val channels = mutableMapOf<Int, String>()
    private val offsets = mutableMapOf<Int, Long>()
    private val applied = mutableMapOf<Int, Long>()
    private var nextChannel = 1
    private var watching = false

    fun handle(f: Frame) {
        val n = f.channel
        when {
            n == 0 && f.kind == FrameKind.DATA -> {
                val msg = runCatching { json.parseToJsonElement(f.payload.toString(Charsets.UTF_8)).jsonObject }.getOrNull()
                msg?.let(::control)
            }
            f.kind == FrameKind.DATA -> input(n, f)
            f.kind == FrameKind.CLOSE -> channels.remove(n)
            else -> {}
        }
    }

    /** The fixed Workspaces, then the ones Settings added: a Workspace added in the app is one Start Task can pick. */
    private val workspaces: List<Workspace>
        get() = (fixedWorkspaces + settings.current.workspaces
            .filter { w -> fixedWorkspaces.none { it.name == w.name } }
            .map { Workspace(it.name, it.root, it.repos, agent = it.agent.command?.trim()?.split(" ")?.first() ?: CLAUDE) })
            // The Projects are the ones Settings shows.
            .map { w -> w.copy(projects = settings.current.workspaces.firstOrNull { it.name == w.name }?.projects.orEmpty(), agents = agentsOf(w)) }

    /** The agents a Task can name, by the host's rule (ADR 0137). */
    private fun agentsOf(ws: Workspace): List<WorkspaceAgent> {
        val names = settings.current.workspaces.firstOrNull { it.name == ws.name }?.subscriptions.orEmpty()
        return AgentKind.entries.map { kind ->
            val login = settings.current.subscriptions.any { it.agent == kind.id && (names.isEmpty() || it.name in names) }
            val why = if (names.isEmpty()) {
                "${kind.title} is not installed on this host. Install it, or start on ${kind.other.title}."
            } else {
                "Workspace \"${ws.name}\" has no ${kind.title} login. Add a ${kind.title} subscription to it in Settings, or start on ${kind.other.title}."
            }
            WorkspaceAgent(kind.id, why.takeUnless { login || ws.primary == kind })
        }
    }

    /** Settings' Workspaces whose Routines are turned off, as the daemon reports them. */
    private fun routinesOff(): List<RoutinesOff> = settings.current.workspaces
        .filter { !it.routinesEnabled && it.routines.isNotEmpty() }
        .map { RoutinesOff(it.name, it.routines.size) }

    private fun input(n: Int, f: Frame) {
        val (seq, bytes) = f.splitU64() ?: return
        val id = channels[n] ?: return
        if (seq > (applied[n] ?: 0)) {
            applied[n] = seq
            if (bytes.contentEquals(byteArrayOf(CODEX_COPY_KEY)) && terminals.any { it.id == id && it.status?.app == "codex" }) {
                copyLastMessage(id)
            } else {
                // The demo's program echoes; Return starts a new line.
                show(id, bytes.flatMap { if (it == CR) listOf(CR, LF) else listOf(it) }.toByteArray())
                answered(id)
            }
        }
        write(Frame.ack(n, seq))
    }

    /**
     * Codex sends its copy as OSC 52 when a viewer is attached (docs/findings/codex-clipboard.md).
     * The write is not part of the screen: a later attach does not get it again.
     */
    private fun copyLastMessage(terminal: String) {
        val b64 = java.util.Base64.getEncoder().encodeToString(CODEX_COPIED.toByteArray())
        val osc = "\u001b]52;c;$b64\u0007".toByteArray()
        channels.filterValues { it == terminal }.keys.sorted().forEach { n ->
            val offset = offsets[n] ?: 0
            write(Frame.withU64(n, offset, osc))
            offsets[n] = offset + osc.size
        }
    }

    /** Adds [bytes] to the terminal's screen and to every channel attached to it. */
    private fun show(terminal: String, bytes: ByteArray) {
        screens[terminal] = (screens[terminal] ?: "") + bytes.toString(Charsets.UTF_8)
        channels.filterValues { it == terminal }.keys.sorted().forEach { n ->
            val offset = offsets[n] ?: 0
            write(Frame.withU64(n, offset, bytes))
            offsets[n] = offset + bytes.size
        }
    }

    private fun control(m: JsonObject) {
        val id = m.long("id") ?: 0
        val item = m.str("item") ?: ""
        when (m.str("type")) {
            "hello" -> {
                if (m.long("version") != 2L) return send(error(null, "version", "this server speaks protocol 2"))
                send(buildJsonObject {
                    put("type", "welcome"); put("version", 2); put("server", "muxa demo"); put("backend", "demo")
                    put("token", "demo"); put("resumed", buildJsonArray {})
                    host?.let { put("host", enc(it)) }
                })
            }
            "terminals" -> reply(id, "terminals" to enc(terminals.filter { it.live }))
            "attach" -> attach(id, m.str("terminal") ?: "")
            "detach" -> {
                val n = m.long("channel")?.toInt() ?: 0
                channels.remove(n)
                write(Frame(n, FrameKind.CLOSE, ByteArray(0)))
                reply(id)
            }
            "start-task" -> startTask(id, m)
            "watch" -> {
                watching = true
                reply(id)
            }
            "inbox" -> reply(id, "inbox" to enc(inbox))
            "parse-capture" -> reply(id, "capture" to enc(capture(m.str("text") ?: "", m.str("today") ?: "")))
            "inbox-add" -> {
                val kind = ItemKind.entries.firstOrNull { it.wire == m.str("kind") } ?: ItemKind.TODO
                val new = InboxItem(
                    newId(), kind, m.str("title") ?: "", note = m.str("note"), workspace = m.str("workspace"),
                    due = m.str("due"), created = now(), source = "capture",
                )
                change(id) { it.copy(items = listOf(new) + it.items) }
            }
            "inbox-move" -> {
                val index = m.long("index")?.toInt() ?: 0
                change(id) { i ->
                    val moved = i.items.firstOrNull { it.id == item } ?: return@change null
                    val rest = i.items - moved
                    i.copy(items = rest.toMutableList().apply { add(index.coerceIn(0, rest.size), moved) })
                }
            }
            "inbox-later" -> change(id) { i ->
                val moved = i.items.firstOrNull { it.id == item } ?: return@change null
                i.copy(items = i.items - moved + moved)
            }
            "inbox-done" -> change(id) { i ->
                val done = i.items.firstOrNull { it.id == item } ?: return@change null
                i.copy(items = i.items - done, done = listOf(done) + i.done, bots = counted(i.bots, done, deleted = false))
            }
            "inbox-reopen" -> change(id) { i ->
                val open = i.done.firstOrNull { it.id == item } ?: return@change null
                i.copy(items = listOf(open) + i.items, done = i.done - open)
            }
            "inbox-delete" -> change(id) { i ->
                if (i.items.none { it.id == item } && i.done.none { it.id == item }) return@change null
                val open = i.items.firstOrNull { it.id == item }
                i.copy(
                    items = i.items.filter { it.id != item }, done = i.done.filter { it.id != item },
                    bots = open?.let { counted(i.bots, it, deleted = true) } ?: i.bots,
                )
            }
            "inbox-delete-older" -> deleteOlder(id, m) { true }
            "inbox-delete-category" -> {
                val category = m.str("category") ?: return send(error(id, "bad-request", "category is missing"))
                deleteOlder(id, m) { (it.category ?: "") == category }
            }
            "inbox-protect" -> protect(id, item, now())
            "inbox-unprotect" -> protect(id, item, null)
            "task-review" -> {
                val t = terminals.firstOrNull { it.id == m.str("terminal") }
                val review = InboxItem(
                    newId(), ItemKind.REVIEW, "Review ${t?.branch ?: "the Task"}", note = m.str("note"),
                    created = now(), source = "task",
                )
                threads.reviewed(review)
                change(id) { it.copy(items = listOf(review) + it.items) }
            }
            "inbox-approve" -> approve(id, item, force = m.str("worktree") == "force")
            "task-shell" -> taskShell(id, m.str("terminal"))
            "login-start" -> loginStart(id, m.str("subscription"))
            "close-terminal" -> {
                val t = terminals.firstOrNull { it.id == m.str("terminal") }
                if (t == null || !t.isTaskShell) return send(error(id, "bad-request", "only a Task's shell closes this way"))
                remove(t.id)
                reply(id)
            }
            "close-task" -> closeTask(id, m)
            "pause-task" -> pauseTask(id, m.str("terminal") ?: "")
            "resume-task" -> resumeTask(id, m.str("terminal") ?: "")
            "restart-task" -> restartTask(id, m.str("terminal") ?: "", (m["chrome"] as? JsonPrimitive)?.booleanOrNull)
            "plan-approve" -> approvePlan(id, m)
            "plan-stop" -> stopPlan(id, m.str("thread"))
            "task-message" -> messageTask(id, m.str("terminal").orEmpty(), m.str("text").orEmpty())
            "workspace-message" -> messageWorkspaceBot(id, m.str("workspace"), m.str("text"), m.str("thread"), m.str("project"), m.images())
            "workspace-read" -> {
                workspaceBot.read(m.str("workspace").orEmpty(), m.str("project"), m.str("thread"))
                reply(id)
                sendBots()
            }
            "message-image" -> keepImage(id, m)
            "message-file" -> fileMessage(id, m.str("text"), m.images())
            "filings" -> reply(id, "filings" to enc(filings.list))
            "filing-send" -> {
                val known = filings.list.firstOrNull { it.id == m.str("filing") }
                    ?: return send(error(id, "not-found", "no such message"))
                if (known.isSent) return reply(id, "filing" to enc(known))
                messageWorkspaceBot(id, m.str("workspace"), known.text, null, m.str("project"), known.images, filing = known.id)
            }
            "filing-drop" -> {
                filings.drop(m.str("filing"))
                reply(id)
                sendFilings()
            }
            "workspace-bots" -> reply(
                id, "bots" to enc(workspaceBot.bots), "images" to JsonPrimitive(botTakes != BotTakes.NOTHING), "files" to JsonPrimitive(botTakes == BotTakes.FILES),
            )
            "threads" -> reply(id, "threads" to enc(threads.list))
            "thread" -> threads.record(m.str("thread"))?.let { reply(id, "thread" to enc(it.thread), "log" to enc(it.log), "outputs" to enc(it.outputs)) } ?: noThread(id)
            "thread-output" -> threadOutput(id, m)
            "thread-done" -> finishThread(id, m)
            "thread-project" -> {
                val found = threads.record(m.str("thread"))?.thread ?: return noThread(id)
                val project = m.str("project")
                val known = workspaces.firstOrNull { it.name == found.workspace }?.projects.orEmpty()
                if (project != null && known.none { it.name == project }) return send(error(id, "bad-request", "no Project $project"))
                threads.setProject(found.id, project)
                reply(id)
                sendThreads()
            }
            "paused-tasks" -> reply(id, "paused" to enc(paused.toList()))
            "opened" -> opened(id, m.str("terminal") ?: "")
            "upload" -> upload(id, m)
            "inbox-request-changes" -> requestChanges(id, item, m.str("comment") ?: "", m.images())
            "inbox-retry" -> retry(id, item)
            "inbox-apply" -> applyProposal(id, item)
            "inbox-suggestion" -> suggestion(id, item, (m["accept"] as? JsonPrimitive)?.booleanOrNull == true)
            "workspaces" -> reply(id, "workspaces" to enc(workspaces.map(::withTasks)))
            "disk" -> reply(id, "rows" to enc(DemoHost.DISK))
            "host" -> reply(id, "host" to enc(hostReport()))
            "host-watch" -> {
                // The demo never changes, so one notification is all a 10 s timer would add.
                reply(id)
                send(buildJsonObject { put("type", "host"); put("host", enc(hostReport())) })
            }
            "host-unwatch" -> reply(id)
            "host-check" -> reply(id, "host_check" to enc(hostCheck))
            "subscriptions" -> reply(id, "subscriptions" to enc(subscriptions))
            "token-usage" -> reply(id, "token_usage" to enc(tokenUsage.copy(day = m.str("day") ?: tokenUsage.day)))
            "routines" -> reply(id, "routines" to enc(routines), "problems" to buildJsonArray {}, "off" to enc(routinesOff()))
            "run-routine" -> if (startRoutine(id, routines.indexOfFirst { it.name == m.str("name") })) reply(id)
            "reader-list" -> {
                val kind = readerKind(id, m) ?: return
                reply(id, "list" to enc(ReaderList(root = "app", entries = listed(kind, html = (m["html"] as? JsonPrimitive)?.booleanOrNull == true))))
            }
            "reader-open" -> {
                val kind = readerKind(id, m) ?: return
                val path = m.str("path")
                val file = files[kind].orEmpty().firstOrNull { it.entry.path == path }
                    ?: return send(error(id, "bad-request", "$path is not a listed file"))
                val n = nextReader++
                reply(id, "reader" to JsonPrimitive(n), "content" to enc(file.content))
            }
            "reader-close" -> reply(id)
            "chat-open" -> {
                val terminal = m.str("terminal") ?: ""
                if (terminals.none { it.id == terminal && it.isTaskAgent }) {
                    return send(error(id, "bad-request", "$terminal is not a Task's agent"))
                }
                val update = chats[terminal] ?: ChatUpdate(reset = true, entries = emptyList())
                chatOf[nextChat] = terminal
                val n = "chat" to JsonPrimitive(nextChat++)
                if (chatImages == null) reply(id, n, "update" to enc(update))
                else reply(id, n, "update" to enc(update), "images" to JsonPrimitive(true))
            }
            "chat-image" -> {
                val path = m.str("path").orEmpty()
                val plain = path.removePrefix("./")
                val data = chatImages?.get(plain) ?: files[ReaderKind.IMAGES]?.firstOrNull { it.entry.path == plain }?.content?.data
                    ?: return send(error(id, "bad-request", "The image is not on the host."))
                reply(id, "content" to enc(ReaderContent(path, data = data)))
            }
            "chat-close" -> {
                m.long("chat")?.let { chatOf.remove(it.toInt()) }
                reply(id)
            }
            "loops" -> reply(id, "loops" to enc(loops.values.toList()))
            "loop-start" -> {
                val terminal = m.str("terminal") ?: ""
                if (terminals.none { it.id == terminal && it.isTaskAgent }) {
                    return send(error(id, "bad-request", "$terminal is not a Task's agent"))
                }
                val spec = (m["loop"] as? JsonObject)?.let { json.decodeFromJsonElement<LoopSpec>(it) } ?: LoopSpec()
                val previous = if ((m["reset"] as? JsonPrimitive)?.booleanOrNull == true) null else loops[terminal]
                reply(id, "loop" to enc(armLoop(terminal, spec, previous)))
            }
            "loop-stop" -> {
                val terminal = m.str("terminal") ?: ""
                val lp = loops[terminal] ?: return send(error(id, "bad-request", "$terminal has no Task Loop"))
                val stopped = if (lp.isActive) lp.copy(state = "stopped", reason = "user", since = now()) else lp
                setLoop(stopped)
                reply(id, "loop" to enc(stopped))
            }
            "settings" -> reply(id, "settings" to enc(settings.current))
            "settings-update" -> try {
                val ops = (m["ops"] as? JsonArray).orEmpty().map { it as? JsonObject ?: JsonObject(emptyMap()) }
                reply(id, "settings" to enc(settings.update(m.str("revision") ?: "", ops)))
                ops.mapNotNull { SettingsOp.fromJson(it) as? SettingsOp.BotRename }.forEach(::renameBot)
            } catch (e: DemoSettings.Refusal) {
                send(error(id, e.code, e.message ?: ""))
            }
            else -> send(error(id, "bad-request", "unknown request"))
        }
    }

    private fun hostReport() = DemoHost.report(terminals, System.currentTimeMillis())

    private fun setLoop(lp: LoopInfo) {
        loops[lp.terminal] = lp
        if (watching) send(buildJsonObject { put("type", "loops"); put("loops", enc(loops.values.toList())) })
    }

    /** The kind of a Reader request on a terminal with a folder, or null after an error. */
    /** HTML documents only for a client that asks, as the host lists them. */
    private fun listed(kind: ReaderKind, html: Boolean): List<ReaderEntry> =
        files[kind].orEmpty().map { it.entry }.filter {
            when (OutputKind.of(it.path)) {
                OutputKind.HTML -> html
                OutputKind.TEXT -> kind != ReaderKind.DOCS
                OutputKind.IMAGE, OutputKind.MARKDOWN -> true
            }
        }

    private fun threadOutput(id: Long, m: JsonObject) {
        val path = m.str("path").orEmpty()
        val outputs = threads.record(m.str("thread"))?.outputs.orEmpty()
        if (outputs.none { it.terminal == m.str("terminal") && path in it.files }) {
            return send(error(id, "not-found", "$path is not an output of the Thread"))
        }
        val file = (files[ReaderKind.DOCS].orEmpty() + files[ReaderKind.IMAGES].orEmpty()).firstOrNull { it.entry.path == path }
            ?: return send(error(id, "bad-request", "$path is no longer on the host"))
        reply(id, "content" to enc(file.content))
    }

    private fun readerKind(id: Long, m: JsonObject): ReaderKind? {
        if (terminals.firstOrNull { it.id == m.str("terminal") }?.taskDir == null) {
            send(error(id, "bad-request", "this terminal has no folder: only a Task's agent or a Routine run has a Reader"))
            return null
        }
        return ReaderKind.entries.firstOrNull { it.wire == m.str("kind") }
    }

    private fun attach(id: Long, terminal: String) {
        if (terminals.none { it.id == terminal }) return send(error(id, "not-found", "no terminal $terminal"))
        val n = nextChannel++
        channels[n] = terminal
        reply(id, "channel" to JsonPrimitive(n))
        send(buildJsonObject { put("type", "paint"); put("channel", n) })
        val screen = (screens[terminal] ?: "").toByteArray(Charsets.UTF_8)
        write(Frame.withU64(n, 0, screen))
        offsets[n] = screen.size.toLong()
    }

    /** The first branch is the working place; without one, a folder named after the title. A `loop` starts its Task Loop. */
    private fun startTask(id: Long, m: JsonObject) {
        val title = m.str("title") ?: "Task"
        val places = (m["places"] as? JsonArray).orEmpty()
        val loop = m["loop"] as? JsonObject
        val wsName = m.str("workspace") ?: "app"
        val workspace = workspaces.firstOrNull { it.name == wsName }
        val thread = m.str("thread")
        if (thread != null && threads.record(thread) == null) return noThread(id)
        val project = m.str("project")
        if (project != null && workspace?.projects.orEmpty().none { it.name == project }) return send(error(id, "bad-request", "no Project $project"))
        val bot = m.str("bot")
        if (bot != null && !BOT_NAME.matches(bot)) return send(error(id, "bad-request", "a Bot's name is lowercase letters, digits, - and _"))
        val chrome = (m["chrome"] as? JsonPrimitive)?.booleanOrNull == true
        val named = m.str("agent")
        if (named != null && AgentKind.ofId(named) == null) return send(error(id, "bad-request", "agent must be claude-code or codex"))
        // The Task's own, else its Thread's (ADR 0137).
        val asked = named ?: threads.record(thread)?.thread?.agent
        val claude = asked?.let { it == Terminal.CLAUDE_CODE } ?: (workspace?.primary == AgentKind.CLAUDE)
        if (chrome && bot == null && !claude) return send(error(id, "bad-request", CHROME_REFUSAL))
        // Every agent gets all the Workspace's connections and the servers that
        // are on (ADR 0075, 0117); `connections` and `mcp` in the request are ignored.
        val connections = workspace?.connections.orEmpty().map { it.name }
        val off = mcpOff(wsName)
        val servers = workspace?.mcp.orEmpty().map { it.name }.filter { it !in off }
        val specs = places.mapNotNull { it as? JsonObject }
        val first = specs.firstOrNull { it.str("kind") == "branch" }
        val branch = first?.str("branch")
        val checkout = specs.firstOrNull { it.str("kind") == "checkout" }?.str("repo")
        val repo = first?.str("repo") ?: checkout
        // An `existing` place or a checkout is adopted as it is: it is the Task's folder.
        val adopted = specs.firstOrNull { it.str("kind") == "existing" }?.str("path")
            ?: checkout?.let { "${workspace?.root ?: "/demo"}/$it" }
        val dir = adopted ?: if (branch != null) "${repo ?: "/demo"}-$branch" else "/demo/tasks/$title"
        val own = agentOf(workspace, wsName, bot, skipFallback = chrome || adopted != null || asked != null)
        if (asked != null && asked != own.first) {
            if (bot != null) return send(error(id, "bad-request", "a talk with a Bot runs on its Workspace's agent; start it without another agent"))
            workspace?.agents?.firstOrNull { it.agent == asked }?.why?.let { return send(error(id, "bad-request", it)) }
        }
        val agent = (asked ?: own.first) to own.second
        // As the server: another Workspace's Task in the place is refused, not handed over.
        terminals.firstOrNull { it.live && it.isTaskAgent && it.taskDir == dir }?.let {
            val other = it.labels["muxa.workspace"]
            if (other != null && other != wsName) return send(error(id, "conflict", inUse(branch, dir, other)))
            return reply(id, "terminal" to enc(it), "existing" to JsonPrimitive(true))
        }
        paused.firstOrNull { it.terminal.taskDir == dir }?.terminal?.labels?.get("muxa.workspace")?.let { other ->
            if (other != wsName) return send(error(id, "conflict", inUse(branch, dir, other)))
        }
        val labels = buildMap {
            put("muxa.kind", "task"); put("muxa.role", "agent"); put("muxa.dir", dir); put("muxa.workspace", wsName)
            put("muxa.title", title)
            if (branch != null) put("muxa.branch", branch)
            if (repo != null) put("muxa.repo", repo)
            if (checkout != null) put("muxa.checkout", checkout)
            if (connections.isNotEmpty()) put("muxa.connections", enc(connections).toString())
            if (servers.isNotEmpty()) put("muxa.mcp", enc(servers).toString())
            if (bot != null) put("muxa.bot", bot)
            if (chrome) put("muxa.chrome", "on")
            put("muxa.agent", agent.first)
            agent.second?.let { put("muxa.fallback", it.primaryFullUntil.toString()); put("muxa.subscription", it.login) }
        }
        val t = Terminal(
            newTerminalId(), title, live = true, status = TerminalStatus("working", agent.first),
            labels = labels, cols = 80, rows = 24, stateSinceMs = nowMs(),
        )
        terminals += t
        screens[t.id] = "Starting the agent for $title…\r\n"
        reply(id, "terminal" to enc(t), "existing" to JsonPrimitive(false))
        if (watching) send(buildJsonObject { put("type", "changed"); put("terminal", enc(t)) })
        // An agent in a paused Task's place ends the pause (ADR 0104).
        paused.firstOrNull { it.terminal.taskDir == dir }?.let { unpause(it.terminal.id, t.id) }
        if (bot == null) {
            val read = specs.firstOrNull { it.str("kind") == "read" }?.str("repo")
            threads.start(t, thread, m.str("goal"), project = project ?: workspace?.projectOf(repo ?: read)?.name, agent = named)
            sendThreads()
        }
        loop?.let { armLoop(t.id, json.decodeFromJsonElement<LoopSpec>(it), null) }
    }

    /** The plan's one open item (ADR 0125). */
    private fun showPlan(id: String) {
        val thread = threads.record(id)?.thread ?: return
        endPlanItems(id)
        val item = InboxItem(
            "plan$id-${thread.plan?.revision}", ItemKind.DECIDE, "Approve the plan: ${thread.title}", note = thread.plan?.summary,
            workspace = thread.workspace, created = now(), source = "task", thread = id,
        )
        inbox = inbox.copy(revision = inbox.revision + 1, items = listOf(item) + inbox.items)
        sendInbox()
    }

    private fun endPlanItems(thread: String) = endItems { it.thread == thread }

    private fun endItems(ends: (InboxItem) -> Boolean) {
        val (old, rest) = inbox.items.partition(ends)
        if (old.isEmpty()) return
        inbox = inbox.copy(revision = inbox.revision + 1, items = rest, done = old + inbox.done)
        sendInbox()
    }

    private fun sendInbox() {
        if (watching) send(buildJsonObject { put("type", "inbox"); put("inbox", enc(inbox)) })
    }

    /** Starts the first step; the demo's agents never finish it. */
    private fun approvePlan(id: Long, m: JsonObject) {
        val thread = threads.record(m.str("thread"))?.thread
        val plan = thread?.plan ?: return noThread(id)
        if (plan.state != "proposed" || (m["revision"] as? JsonPrimitive)?.longOrNull != plan.revision.toLong()) {
            return send(error(id, "conflict", "the plan changed meanwhile; read it again"))
        }
        val step = plan.steps.first()
        // The step's agent, else its Thread's (ADR 0137).
        val kind = AgentKind.ofId(step.agent ?: thread.agent) ?: AgentKind.CLAUDE
        val labels = mapOf(
            "muxa.kind" to "task", "muxa.role" to "agent", "muxa.dir" to "/demo/plan-${terminals.size}",
            "muxa.workspace" to thread.workspace.orEmpty(), "muxa.title" to step.title, "muxa.agent" to kind.id,
            "muxa.repo" to step.place.repo.orEmpty(), "muxa.branch" to step.place.branch.orEmpty(),
        )
        val t = Terminal(
            newTerminalId(), step.title, live = true, status = TerminalStatus("working", kind.command),
            labels = labels, cols = 80, rows = 24, stateSinceMs = nowMs(),
        )
        terminals += t
        screens[t.id] = "Starting the agent for ${step.title}…\r\n"
        threads.start(t, thread.id, step.goal, byBot = true)
        threads.editPlan(thread.id) { p ->
            p.copy(state = "active", steps = p.steps.map { if (it.id == step.id) it.copy(state = "working", terminal = t.id) else it })
        }
        threads.note(thread.id, "plan-approved", "")
        endPlanItems(thread.id)
        reply(id)
        if (watching) send(buildJsonObject { put("type", "changed"); put("terminal", enc(t)) })
        sendThreads()
    }

    private fun stopPlan(id: Long, thread: String?) {
        if (thread == null || threads.record(thread)?.thread?.plan == null) return noThread(id)
        threads.editPlan(thread) { it.copy(state = "stopped") }
        threads.note(thread, "plan-stopped", "")
        endPlanItems(thread)
        reply(id)
        sendThreads()
    }

    /** [answersItem]: the reply is the Inbox, once the Bot changed it. */
    /** The host looks for the place; the demo finds it at once (ADR 0128). */
    private fun fileMessage(id: Long, message: String?, images: List<String>) {
        val text = message?.trim().orEmpty()
        if (text.isEmpty() && images.isEmpty()) return send(error(id, "bad-request", "the message is empty"))
        val filing = filings.add(text, images, now())
        val place = DemoFilings.place(text, workspaces)
        if (place != null) return messageWorkspaceBot(id, place.workspace, text, null, place.project, images, filing = filing.id)
        val asks = filings.edit(filing.id) { f -> f.copy(state = "choose", choices = workspaces.take(3).map { FilingPlace(it.name) }) }
        reply(id, "filing" to enc(asks))
        sendFilings()
    }

    private fun sendFilings() {
        if (watching) send(buildJsonObject { put("type", "filings"); put("filings", enc(filings.list)) })
    }

    private fun messageWorkspaceBot(
        id: Long, to: String?, message: String?, picked: String?, writtenIn: String? = null,
        images: List<String> = emptyList(), answersItem: Boolean = false, filing: String? = null,
    ) {
        if (!keptImages.containsAll(images)) return send(error(id, "bad-request", "an image is no longer on the host; add it again"))
        val text = MessageImages.message(message?.trim().orEmpty(), images.map { ".muxa/uploads/$it" })
        if (text.isEmpty()) return send(error(id, "bad-request", "the message is empty"))
        val workspace = workspaces.firstOrNull { it.name == to }
            ?: return send(error(id, "bad-request", "no such Workspace"))
        if (picked != null && threads.record(picked) == null) return noThread(id)
        // The demo's Bot reads the agent from the user's words (ADR 0137).
        val codex = Terminal.CODEX.takeIf { text.contains("codex", ignoreCase = true) }
        fun agent(title: String, dir: String, more: Map<String, String>): Terminal {
            val labels = mapOf(
                "muxa.kind" to "task", "muxa.role" to "agent", "muxa.dir" to dir, "muxa.workspace" to workspace.name,
                "muxa.title" to title, "muxa.agent" to Terminal.CLAUDE_CODE,
            ) + more
            val t = Terminal(
                newTerminalId(), title, live = true, status = TerminalStatus("working", AgentKind.ofId(labels["muxa.agent"])?.command),
                labels = labels, cols = 80, rows = 24, stateSinceMs = nowMs(),
            )
            terminals += t
            screens[t.id] = "Starting the agent for $title…\r\n"
            return t
        }
        val bot = terminals.firstOrNull { it.live && it.isWorkspaceBot && it.labels["muxa.workspace"] == workspace.name }
            ?: agent("Workspace Bot", "/demo/tasks/workspace-bot", mapOf("muxa.bot" to WorkspaceBot.NAME))
        val project = writtenIn ?: workspace.projectOf(workspace.repos.firstOrNull())?.name
        if (filing != null) {
            val place = FilingPlace(workspace.name, writtenIn)
            reply(id, "filing" to enc(filings.edit(filing) { it.copy(state = "sent", place = place, terminal = bot.id, choices = emptyList()) }))
            sendFilings()
        } else if (!answersItem) {
            reply(id, "terminal" to enc(bot))
        }
        picked?.let { threads.note(it, "message", text) }
        if (botThinks > Duration.ZERO && !answersItem) {
            thinking += Thought(text, bot.id, workspace.name, writtenIn, picked)
            return if (thinking.size == 1) think() else showTalk(thinking.last(), BotTalkState.QUEUED)
        }

        val open = picked?.let { threads.record(it) }?.thread?.tasks?.lastOrNull { t ->
            !t.closed && terminals.any { it.id == t.terminal && it.live }
        }
        val answer = if (picked != null && threads.record(picked)?.thread?.plan?.state == "proposed") {
            threads.editPlan(picked) { it.copy(revision = it.revision + 1, summary = "Changed as you asked: $text") }
            showPlan(picked)
            workspaceBot.acted(workspace.name, WorkspaceBotAction(now(), "plan", DemoWorkspaceBot.title(text), picked))
            "I changed the plan. Approve it in the Inbox."
        } else if (picked == null && text.contains("plan", ignoreCase = true)) {
            val title = DemoWorkspaceBot.title(text)
            val thread = threads.propose(title, workspace.name, workspace.repos.firstOrNull() ?: "app", text, project, codex)
            threads.note(thread, "message", text)
            showPlan(thread)
            workspaceBot.acted(workspace.name, WorkspaceBotAction(now(), "plan", title, thread))
            "I split this into two steps. They start when you approve the plan in the Inbox."
        } else if (open != null) {
            show(open.terminal, "$text\r\n".toByteArray(Charsets.UTF_8))
            threads.said(open.terminal, "bot-reply", text)
            workspaceBot.acted(workspace.name, WorkspaceBotAction(now(), "reply", open.title, picked, open.terminal))
            "I asked the agent of “${open.title}” to do that."
        } else {
            val title = DemoWorkspaceBot.title(text)
            val repo = workspace.repos.firstOrNull() ?: "app"
            val n = terminals.size
            val on = codex ?: threads.record(picked)?.thread?.agent ?: Terminal.CLAUDE_CODE
            val t = agent(title, "/demo/$repo-$n", mapOf("muxa.repo" to repo, "muxa.branch" to "bot/$n", "muxa.agent" to on))
            threads.start(t, picked, text, byBot = true, project = project, agent = codex)
            val thread = threads.threadOf(t.id)
            if (picked == null && thread != null) threads.note(thread, "message", text)
            workspaceBot.acted(workspace.name, WorkspaceBotAction(now(), "start-task", title, thread, t.id))
            if (watching) send(buildJsonObject { put("type", "changed"); put("terminal", enc(t)) })
            "I started a Task for this in $repo. It asks for your review in the Inbox when it is ready."
        }
        say(bot.id, listOf(workspaceBot.entry("user", text), workspaceBot.entry("assistant", answer)))
        val at = terminals.indexOfFirst { it.id == bot.id }
        terminals[at] = terminals[at].copy(status = TerminalStatus("done", CLAUDE))
        if (watching) send(buildJsonObject { put("type", "changed"); put("terminal", enc(terminals[at])) })
        workspaceBot.talk(workspace.name, writtenIn, picked, BotTalkState.UNREAD)
        sendBots()
        if (answersItem) reply(id, "inbox" to enc(inbox))
        sendThreads()
    }

    private fun sendBots() {
        if (watching) send(buildJsonObject { put("type", "workspace-bots"); put("bots", enc(workspaceBot.bots)) })
    }

    private fun showTalk(t: Thought, state: BotTalkState) {
        workspaceBot.talk(t.workspace, t.project, t.thread, state)
        sendBots()
    }

    /** Works on the first message of [thinking], then on the next. */
    private fun think() {
        val t = thinking.firstOrNull() ?: return
        showStatus(t.bot, "working")
        showTalk(t, BotTalkState.WORKING)
        later(botThinks) {
            thinking.removeFirst()
            say(t.bot, listOf(workspaceBot.entry("user", t.text), workspaceBot.entry("assistant", "Two letters and the checklist are left.")))
            showStatus(t.bot, "done")
            showTalk(t, BotTalkState.UNREAD)
            think()
        }
    }

    private fun showStatus(terminal: String, state: String) {
        val at = terminals.indexOfFirst { it.id == terminal }.takeIf { it >= 0 } ?: return
        terminals[at] = terminals[at].copy(status = TerminalStatus(state, CLAUDE))
        if (watching) send(buildJsonObject { put("type", "changed"); put("terminal", enc(terminals[at])) })
    }

    /** Adds [entries] to the terminal's conversation, also where it is open. */
    /** One reply that grows, with an image in it. */
    private fun writeSlowly(terminal: String, entry: String, lines: List<String> = emptyList()) {
        val n = lines.size + 1
        if (n > SLOW_LINES) return
        later(writesSlowly) {
            val now = lines + if (n == 5) "![Layout A with your change](Output/board.png)" else "Step $n of $SLOW_LINES is done."
            say(terminal, listOf(ChatEntry(entry, "assistant", now.joinToString("\n\n"))))
            writeSlowly(terminal, entry, now)
        }
    }

    private fun say(terminal: String, entries: List<ChatEntry>) {
        chats[terminal] = ChatUpdate(reset = true, entries = ChatUpdate(entries = entries).appliedTo(chats[terminal]?.entries.orEmpty()))
        for ((n, _) in chatOf.filterValues { it == terminal }) {
            send(buildJsonObject { put("type", "chat"); put("chat", JsonPrimitive(n)); put("update", enc(ChatUpdate(entries = entries))) })
        }
    }

    private fun agentOf(workspace: Workspace?, name: String, bot: String?, skipFallback: Boolean): Pair<String, AgentFallback?> {
        val ws = settings.current.workspaces.firstOrNull { it.name == name }
        val kind = AgentKind.of(ws?.agent?.command ?: workspace?.agent) ?: AgentKind.CLAUDE
        val botCanUseCodex = ws?.claudeConnectors != true
        val primary = if (bot != null && !botCanUseCodex) {
            AgentKind.CLAUDE
        } else kind
        val fallback = if (skipFallback || (bot != null && !botCanUseCodex)) null
        else settings.current.agentFallback(name, subscriptions, now())?.takeIf { it.primary == primary }
        return (fallback?.target ?: primary).id to fallback
    }

    private fun inUse(branch: String?, dir: String, workspace: String): String {
        val place = if (branch != null) "The branch $branch" else "The folder $dir"
        return "$place is in use by a Task in the Workspace $workspace. Pick another branch, or open that Task."
    }

    /** [ws] with its live Task agents under every connection and MCP server, as the server answers (ADR 0075). */
    private fun withTasks(ws: Workspace): Workspace {
        val agents = terminals.filter { it.live && it.isTaskAgent && it.labels["muxa.workspace"] == ws.name }.map { it.id }
        val off = mcpOff(ws.name)
        return ws.copy(
            connections = ws.connections.map { it.copy(usedBy = it.usedBy.copy(tasks = agents)) },
            mcp = ws.mcp.filter { it.name !in off }.map { it.copy(usedBy = it.usedBy.copy(tasks = agents)) },
        )
    }

    /** The servers Settings turned off: the server lists only what agents get (ADR 0117). */
    private fun mcpOff(workspace: String?): Set<String> =
        settings.current.workspaces.firstOrNull { it.name == workspace }?.mcp.orEmpty()
            .filter { !it.enabled }.map { it.name }.toSet()

    private fun armLoop(terminal: String, spec: LoopSpec, previous: LoopInfo?): LoopInfo {
        val lp = LoopInfo(
            terminal, spec.check ?: "make test", spec.maxAttempts ?: 3, spec.timeout ?: 600, "armed",
            previous?.attempts ?: 0, now(), now(),
        )
        setLoop(lp)
        return lp
    }

    /** Marks the Routine at [at] running; false after an error. */
    private fun startRoutine(id: Long, at: Int): Boolean {
        if (at < 0) return false.also { send(error(id, "bad-request", "no such Routine")) }
        val r = routines[at]
        if (r.runningSince != null) return false.also { send(error(id, "conflict", "${r.name} already runs")) }
        routines[at] = r.copy(runningSince = now())
        return true
    }

    /** Closes the Task: its agent terminal goes away. A worktree that holds work needs [force]. */
    private fun approve(id: Long, item: String, force: Boolean) {
        val review = openItem(id, item, ItemKind.REVIEW) ?: return
        val terminal = review.terminal ?: return send(error(id, "bad-request", "$item has no Task"))
        losesWork[item]?.takeIf { !force }?.let { return send(error(id, "would-lose-work", it)) }
        removeWithShells(terminal)
        threads.close(terminal, "approved")
        resolve(id, review)
        sendThreads()
    }

    /** A shell beside a live Task agent, in its folder; three at most (ADR 0079). */
    private fun taskShell(id: Long, terminal: String?) {
        val agent = terminals.firstOrNull { it.id == terminal && it.live && it.isTaskAgent }
        val dir = agent?.taskDir ?: return send(error(id, "bad-request", "a shell starts beside a live Task's agent"))
        if (terminals.count { it.live && it.isTaskShell && it.taskDir == dir } >= MAX_SHELLS) {
            return send(error(id, "conflict", "a Task has at most $MAX_SHELLS shells; close one first"))
        }
        val labels = buildMap {
            put("muxa.kind", "task"); put("muxa.role", "shell"); put("muxa.dir", dir)
            agent.labels["muxa.workspace"]?.let { put("muxa.workspace", it) }
            agent.labels["muxa.title"]?.let { put("muxa.title", it) }
        }
        val t = Terminal(newTerminalId(), agent.name?.let { "$it-sh" }, live = true, labels = labels, cols = 80, rows = 24)
        terminals += t
        screens[t.id] = "$dir $ "
        reply(id, "terminal" to enc(t), "existing" to JsonPrimitive(false))
        if (watching) send(buildJsonObject { put("type", "changed"); put("terminal", enc(t)) })
    }

    /** A subscription's login terminal (ADR 0103 §7): one per subscription; its screen shows where the agent asks to log in. */
    private fun loginStart(id: Long, name: String?) {
        val sub = settings.current.subscriptions.firstOrNull { it.name == name }
            ?: return send(error(id, "bad-request", "no subscription named ${name.orEmpty()}"))
        val open = terminals.firstOrNull { it.live && it.labels["muxa.kind"] == "login" && it.labels["muxa.subscription"] == sub.name }
        if (open != null) return reply(id, "terminal" to enc(open), "existing" to JsonPrimitive(true))
        val labels = mapOf("muxa.kind" to "login", "muxa.subscription" to sub.name)
        val t = Terminal(newTerminalId(), "login-${sub.name}", live = true, labels = labels, cols = 80, rows = 24)
        terminals += t
        hostCheck = DemoHost.loggedIn(sub.agent, hostCheck)
        screens[t.id] = if (sub.agent == "codex") "$ codex login\r\nOpen this link to sign in with ChatGPT.\r\n"
        else "$ claude\r\nSelect login method:\r\n › 1. Claude account with subscription\r\n"
        reply(id, "terminal" to enc(t), "existing" to JsonPrimitive(false))
        if (watching) send(buildJsonObject { put("type", "changed"); put("terminal", enc(t)) })
    }

    /** Keeps an upload's name, as the host would write it (ADR 0081); nothing is saved. */
    /** Keeps the name of an image for a message to a Bot (ADR 0134). */
    private fun keepImage(id: Long, m: JsonObject) {
        val name = checkedFile(id, m) ?: return
        val kept = "${name.substringBeforeLast('.')}-${"%08x".format(keptImages.size + 1)}.${name.substringAfterLast('.')}"
        keptImages += kept
        reply(id, "image" to JsonPrimitive(kept))
    }

    private fun JsonObject.images(): List<String> = (this["images"] as? JsonArray).orEmpty().mapNotNull { (it as? JsonPrimitive)?.contentOrNull }

    /** The name of a file the host would take; null after a refusal. */
    private fun checkedFile(id: Long, m: JsonObject): String? {
        val name = m.str("name")?.trim().orEmpty()
        val data = runCatching { java.util.Base64.getDecoder().decode(m.str("data").orEmpty()) }.getOrNull()
        val why = when {
            name.isEmpty() || name.startsWith(".") || '/' in name -> "send the file name only"
            data == null -> "data is not base64"
            data.size > MAX_UPLOAD -> "a file is at most 10 MB"
            else -> return name
        }
        send(error(id, "bad-request", why))
        return null
    }

    private fun upload(id: Long, m: JsonObject) {
        val t = (terminals + paused.map { it.terminal }).firstOrNull { it.id == m.str("terminal") && it.labels["muxa.kind"] == "task" }
            ?: return send(error(id, "bad-request", "files go to a Task"))
        val name = checkedFile(id, m) ?: return
        val dir = t.taskDir.orEmpty()
        val stem = name.substringBeforeLast('.', name)
        val ext = name.substringAfterLast('.', "")
        val file = generateSequence(1) { it + 1 }
            .map { n -> if (n == 1) name else if (ext.isEmpty()) "$name $n" else "$stem $n.$ext" }
            .first { "$dir/$it" !in uploads }
        uploads += "$dir/$file"
        reply(id, "path" to JsonPrimitive(".muxa/uploads/$file"))
    }

    /** Closes a Task, live or paused, without its item, as Approve does, with its shells and open items. */
    private fun closeTask(id: Long, m: JsonObject) {
        val terminal = m.str("terminal")
        val record = paused.firstOrNull { it.terminal.id == terminal }
        val agent = record?.terminal ?: terminals.firstOrNull { it.id == terminal && it.isTaskAgent }
            ?: return send(error(id, "bad-request", "only a Task closes this way"))
        val open = inbox.items.filter { it.terminal == agent.id }
        if (m.str("worktree") != "force") {
            open.firstNotNullOfOrNull { losesWork[it.id] }?.let { return send(error(id, "would-lose-work", it)) }
        }
        if (record != null) {
            paused.remove(record)
            sendPaused()
        } else {
            removeWithShells(agent.id)
        }
        threads.close(agent.id, "closed")
        val ids = open.map { it.id }.toSet()
        change(id) { i -> i.copy(items = i.items.filter { it.id !in ids }, done = open + i.done) }
        sendThreads()
    }

    /** Closes the Thread's open Tasks, then marks it done, by the host's rules (ADR 0131); or opens it again. */
    private fun finishThread(id: Long, m: JsonObject) {
        val thread = threads.record(m.str("thread"))?.thread ?: return noThread(id)
        val done = (m["done"] as? JsonPrimitive)?.booleanOrNull == true
        if (done) {
            val open = thread.tasks.filter { !it.closed }
            val risks = open.mapNotNull { t -> risk(t.terminal)?.let { "\"${t.title}\": $it" } }
            if (m.str("worktree") != "force" && risks.isNotEmpty()) return send(error(id, "would-lose-work", risks.joinToString("\n")))
            if (thread.plan?.isOpen == true) threads.editPlan(thread.id) { it.copy(state = "stopped") }
            val ids = open.map { it.terminal }.toSet()
            if (paused.removeAll { it.terminal.id in ids }) sendPaused()
            for (t in ids) {
                removeWithShells(t)
                threads.close(t, "closed")
            }
            endItems { it.thread == thread.id || it.terminal in ids }
        }
        threads.setDone(thread.id, done)
        reply(id)
        sendThreads()
    }

    /** What closing the Task would stop or lose. */
    private fun risk(terminal: String): String? {
        val agent = terminals.firstOrNull { it.id == terminal && it.live }
        val works = when (agent?.status?.state) {
            "done", "idle" -> null
            "blocked", "waiting" -> "its agent waits for your answer"
            else -> agent?.let { "its agent still works" }
        }
        val loses = inbox.items.filter { it.terminal == terminal }.firstNotNullOfOrNull { losesWork[it.id] }
        return listOfNotNull(works, loses).joinToString("; ").ifEmpty { null }
    }

    /** Keeps a Task's agent as a record, then stops its loop and removes it with its shells (ADR 0104). */
    private fun pauseTask(id: Long, terminal: String) {
        paused.firstOrNull { it.terminal.id == terminal }?.let { return reply(id, "paused" to enc(it)) }
        val agent = terminals.firstOrNull { it.id == terminal } ?: return send(error(id, "not-found", "no terminal $terminal"))
        if (!agent.isTaskAgent) return send(error(id, "bad-request", "only a Task's agent pauses"))
        val record = park(agent)
        reply(id, "paused" to enc(record))
        sendPaused()
    }

    /** Keeps [agent] as a paused record with its active loop, then removes it with its shells. */
    private fun park(agent: Terminal): Paused {
        val active = loops[agent.id]?.takeIf { it.isActive }
        val at = now()
        val record = Paused(
            agent.copy(live = false, status = null, stateSinceMs = at * 1000), at,
            active?.let { LoopSpec(it.check, it.maxAttempts, it.timeout) },
        )
        paused += record
        active?.let { setLoop(it.copy(state = "stopped", reason = "user", since = now())) }
        removeWithShells(agent.id)
        return record
    }

    /** Runs the paused Task's agent again with its labels and title; its loop is armed again. */
    private fun resumeTask(id: Long, terminal: String) {
        val record = paused.firstOrNull { it.terminal.id == terminal }
            ?: return send(error(id, "not-found", "$terminal is not a paused Task"))
        relaunch(id, record, record.terminal.labels)
    }

    /**
     * Pauses the Task, sets Claude in Chrome on its record and resumes it, as the server does (ADR 0107).
     * [terminal] is a live agent or a paused id.
     */
    private fun restartTask(id: Long, terminal: String, chrome: Boolean?) {
        if (chrome == null) return send(error(id, "bad-request", "restart-task needs chrome"))
        val record = paused.firstOrNull { it.terminal.id == terminal }
        val agent = record?.terminal ?: terminals.firstOrNull { it.id == terminal && it.live }
            ?: return send(error(id, "not-found", "no Task $terminal"))
        if (!agent.isTaskAgent) return send(error(id, "bad-request", "only a Task's agent restarts"))
        val program = agent.agent ?: workspaces.firstOrNull { it.name == agent.labels["muxa.workspace"] }?.primary?.id
        if (chrome && agent.bot == null && program != Terminal.CLAUDE_CODE) return send(error(id, "bad-request", CHROME_REFUSAL))
        val kept = record ?: park(agent)
        val labels = if (chrome) kept.terminal.labels + ("muxa.chrome" to "on") else kept.terminal.labels - "muxa.chrome"
        relaunch(id, kept, labels)
    }

    private fun relaunch(id: Long, record: Paused, labels: Map<String, String>) {
        reply(id, "terminal" to enc(runAgain(record, labels)), "existing" to JsonPrimitive(false))
    }

    /** The user's message to a Task (ADR 0132); a paused one runs again with it. */
    private fun messageTask(id: Long, terminal: String, message: String) {
        val text = message.trim()
        if (text.isEmpty()) return send(error(id, "bad-request", "the comment is empty; say what to change"))
        val record = paused.firstOrNull { it.terminal.id == terminal }
        val agent = if (record != null) {
            runAgain(record, record.terminal.labels)
        } else {
            val at = terminals.indexOfFirst { it.id == terminal && it.isTaskAgent && !it.isWorkspaceBot }
            if (at < 0) return send(error(id, "not-found", "no Task $terminal"))
            if (terminals[at].status?.state in setOf("blocked", "waiting")) {
                return send(error(id, "conflict", "the agent waits on a choice; answer it in the Task's Chat first"))
            }
            if (!terminals[at].live) wake(at)
            terminals[at]
        }
        show(agent.id, "$text\r\n".toByteArray(Charsets.UTF_8))
        threads.said(agent.id, "reply", text)
        val n = chats[agent.id]?.entries.orEmpty().size
        say(agent.id, listOf(ChatEntry("m$n", "user", text)))
        if (writesSlowly > Duration.ZERO) writeSlowly(agent.id, "m${n + 1}")
        else say(agent.id, listOf(ChatEntry("m${n + 1}", "assistant", "I'm on it.")))
        reply(id, "terminal" to enc(agent))
        val (reviews, rest) = inbox.items.partition { it.kind == ItemKind.REVIEW && it.terminal == agent.id }
        if (reviews.isNotEmpty()) {
            inbox = inbox.copy(revision = inbox.revision + 1, items = rest, done = reviews + inbox.done)
            sendInbox()
        }
        sendThreads()
    }

    /** Runs the paused Task's agent again with [labels]; its loop is armed again and its items move to it. */
    private fun runAgain(record: Paused, labels: Map<String, String>): Terminal {
        val old = record.terminal
        val t = old.copy(
            id = newTerminalId(), live = true, status = TerminalStatus("working", labels["muxa.agent"] ?: Terminal.CLAUDE_CODE), labels = labels,
            stateSinceMs = nowMs(),
        )
        terminals += t
        screens[t.id] = "Resuming the agent for ${old.taskTitle ?: old.name.orEmpty()}…\r\n"
        chats[old.id]?.let { chats[t.id] = it }
        if (watching) send(buildJsonObject { put("type", "changed"); put("terminal", enc(t)) })
        record.loop?.let { armLoop(t.id, it, loops[old.id]) }
        unpause(old.id, t.id)
        return t
    }

    /** Records when the user opened a Task, live or paused, and tells the watcher (ADR 0106). */
    private fun opened(id: Long, terminal: String) {
        val at = terminals.indexOfFirst { it.id == terminal }
        if (at >= 0) {
            val t = terminals[at].copy(openedMs = nowMs())
            terminals[at] = t
            reply(id)
            if (watching) send(buildJsonObject { put("type", "changed"); put("terminal", enc(t)) })
            return
        }
        val p = paused.indexOfFirst { it.terminal.id == terminal }
        if (p < 0) return send(error(id, "not-found", "no terminal $terminal"))
        paused[p] = paused[p].let { it.copy(terminal = it.terminal.copy(openedMs = nowMs())) }
        reply(id)
        sendPaused()
    }

    /** Drops the paused Task [from] and moves its open items to the agent [to]. */
    private fun unpause(from: String, to: String) {
        paused.removeAll { it.terminal.id == from }
        threads.move(from, to)
        if (inbox.items.any { it.terminal == from }) {
            inbox = inbox.copy(
                revision = inbox.revision + 1,
                items = inbox.items.map { if (it.terminal == from) it.copy(terminal = to) else it },
            )
            if (watching) send(buildJsonObject { put("type", "inbox"); put("inbox", enc(inbox)) })
        }
        sendPaused()
        sendThreads()
    }

    private fun noThread(id: Long) = send(error(id, "not-found", "no such Thread"))

    private fun sendThreads() {
        if (watching) send(buildJsonObject { put("type", "threads"); put("threads", enc(threads.list)) })
    }

    private fun sendPaused() {
        if (watching) send(buildJsonObject { put("type", "paused"); put("paused", enc(paused.toList())) })
    }

    /** Removes a Task's agent, then the shells in its folder, as the server does. */
    private fun removeWithShells(agent: String) {
        val dir = terminals.firstOrNull { it.id == agent }?.taskDir
        remove(agent)
        terminals.filter { it.isTaskShell && dir != null && it.taskDir == dir }.forEach { remove(it.id) }
    }

    /** Removes a terminal and closes its channels. */
    private fun remove(terminal: String) {
        channels.filterValues { it == terminal }.keys.sorted().forEach { n ->
            channels.remove(n)
            write(Frame(n, FrameKind.CLOSE, ByteArray(0)))
        }
        if (terminals.removeAll { it.id == terminal }) {
            screens.remove(terminal)
            if (watching) send(buildJsonObject { put("type", "removed"); put("terminal", terminal) })
        }
    }

    /** A terminal id not in use, also after one was removed; a paused Task keeps its id. */
    private fun newTerminalId(): String = generateSequence(terminals.size + 1) { it + 1 }.map { "t$it" }
        .first { id -> terminals.none { it.id == id } && paused.none { it.terminal.id == id } }

    /** Gives the user's reply to the Task's agent; an ended one runs again first (ADR 0122). */
    private fun requestChanges(id: Long, item: String, comment: String, images: List<String>) {
        val found = openItem(id, item) ?: return
        if (found.thread != null) return messageWorkspaceBot(id, found.workspace, comment, found.thread, images = images, answersItem = true)
        val at = terminals.indexOfFirst { it.id == found.terminal }
        if (at < 0) return send(error(id, "bad-request", "$item has no Task to reply to"))
        if (comment.isBlank()) return send(error(id, "bad-request", "the comment is empty"))
        if (terminals[at].status?.state in setOf("blocked", "waiting")) {
            return send(error(id, "conflict", "the agent waits on a choice; answer it in the Task's Chat first"))
        }
        if (!terminals[at].live) wake(at)
        show(terminals[at].id, "$comment\r\n".toByteArray(Charsets.UTF_8))
        threads.said(terminals[at].id, "reply", comment)
        resolve(id, found)
        sendThreads()
    }

    /** Input to an agent with a waiting item answers it: the agent goes on and the item goes, without Done (ADR 0121). */
    private fun answered(terminal: String) {
        val item = inbox.items.firstOrNull { it.waiting && it.terminal == terminal } ?: return
        val at = terminals.indexOfFirst { it.id == terminal }
        if (at < 0) return
        inbox = inbox.copy(revision = inbox.revision + 1, items = inbox.items - item)
        if (watching) send(buildJsonObject { put("type", "inbox"); put("inbox", enc(inbox)) })
        wake(at)
    }

    /** The agent at [at] runs and works again. */
    private fun wake(at: Int) {
        val t = terminals[at].copy(live = true, status = TerminalStatus("working", terminals[at].status?.app), stateSinceMs = nowMs())
        terminals[at] = t
        if (watching) send(buildJsonObject { put("type", "changed"); put("terminal", enc(t)) })
    }

    /** Runs the item's Routine again, or wakes its Task's agent. */
    private fun retry(id: Long, item: String) {
        val failed = openItem(id, item, ItemKind.FAILED) ?: return
        val routine = failed.routine
        val terminal = failed.terminal
        when {
            routine != null -> {
                val at = routines.indexOfFirst { it.workspace == routine.workspace && it.name == routine.name }
                if (!startRoutine(id, at)) return
            }
            terminal != null -> {
                val at = terminals.indexOfFirst { it.id == terminal }
                if (at < 0) return send(error(id, "bad-request", "the Task's agent is gone"))
                wake(at)
            }
            else -> return send(error(id, "bad-request", "$item has no Routine or Task to retry"))
        }
        resolve(id, failed)
    }

    /** As the server does after a `bot-rename`: the Bot's items, counts and Routines take the new name. */
    private fun renameBot(op: SettingsOp.BotRename) {
        fun moved(item: InboxItem) = if (item.workspace == op.workspace && item.bot == op.from) item.copy(bot = op.to) else item
        val i = inbox
        inbox = i.copy(
            revision = i.revision + 1, items = i.items.map(::moved), done = i.done.map(::moved),
            bots = i.bots.map { if (it.workspace == op.workspace && it.bot == op.from) it.copy(bot = op.to) else it },
        )
        routines.replaceAll { if (it.workspace == op.workspace && it.bot == op.from) it.copy(bot = op.to) else it }
        if (watching) send(buildJsonObject { put("type", "inbox"); put("inbox", enc(inbox)) })
    }

    /** Sends the item's ops as `settings-update` with its revision, then marks it Done (ADR 0083). */
    private fun applyProposal(id: Long, item: String) {
        val decide = openItem(id, item, ItemKind.DECIDE) ?: return
        val proposal = decide.settingsProposal ?: return send(error(id, "bad-request", "$item has no settings proposal"))
        try {
            settings.update(proposal.revision, proposal.ops.map { it.json() })
        } catch (e: DemoSettings.Refusal) {
            val message = if (e.code == "conflict") "the settings changed since the Bot proposed this; ask it again" else e.message.orEmpty()
            return send(error(id, e.code, message))
        }
        resolve(id, decide)
    }

    /**
     * Accept applies the kind, Workspace, due date and note (after the item's own); a split
     * puts its parts in the item's place and the item becomes Done. Either way the suggestion goes.
     */
    private fun suggestion(id: Long, item: String, accept: Boolean) {
        val open = inbox.items.firstOrNull { it.id == item } ?: return send(error(id, "not-found", "no such item"))
        val s = open.suggestion ?: return send(error(id, "bad-request", "$item has no suggestion"))
        val cleared = open.copy(suggestion = null)
        change(id) { i ->
            val at = i.items.indexOf(open)
            val rest = i.items - open
            when {
                !accept -> i.copy(items = i.items.map { if (it === open) cleared else it })
                s.split.isNotEmpty() -> {
                    val parts = s.split.map { title ->
                        InboxItem(newId(), s.kind ?: open.kind, title, workspace = s.workspace ?: open.workspace, created = now(), source = "capture")
                    }
                    i.copy(items = rest.toMutableList().apply { addAll(at, parts) }, done = listOf(cleared) + i.done)
                }
                else -> {
                    val note = listOfNotNull(open.note, s.note).joinToString("\n\n").ifEmpty { null }
                    val accepted = cleared.copy(
                        kind = s.kind ?: open.kind, workspace = s.workspace ?: open.workspace, due = s.due ?: open.due, note = note,
                    )
                    i.copy(items = i.items.map { if (it === open) accepted else it })
                }
            }
        }
    }

    /** The open item of [kind], or null after an error. */
    private fun openItem(id: Long, item: String, kind: ItemKind? = null): InboxItem? {
        val open = inbox.items.firstOrNull { it.id == item }
        if (open == null && inbox.done.none { it.id == item }) return null.also { send(error(id, "not-found", "no such item")) }
        if (open == null || (kind != null && open.kind != kind)) {
            return null.also { send(error(id, "bad-request", "$item is not an open ${kind?.wire.orEmpty()} item")) }
        }
        return open
    }

    private fun resolve(id: Long, item: InboxItem) = change(id) { i -> i.copy(items = i.items - item, done = listOf(item) + i.done) }

    /** Deletes the open and done items older than `days` that [matches] picks; protected items stay (ADR 0118). */
    private fun deleteOlder(id: Long, m: JsonObject, matches: (InboxItem) -> Boolean) {
        val days = m.long("days")?.takeIf { it in 1..MAX_DELETE_DAYS }
            ?: return send(error(id, "bad-request", "days must be 1 to $MAX_DELETE_DAYS"))
        val cutoff = now() - days * DAY
        fun goes(it: InboxItem) = it.created < cutoff && it.protected == null && matches(it)
        change(id) { i ->
            val (old, kept) = i.items.partition(::goes)
            i.copy(
                items = kept, done = i.done.filterNot(::goes),
                bots = old.fold(i.bots) { counts, it -> counted(counts, it, deleted = true) },
            )
        }
    }

    /** Sets or clears `protected` on an open or done item; nothing else changes. */
    private fun protect(id: Long, item: String, at: Long?) = change(id) { i ->
        if (i.items.none { it.id == item } && i.done.none { it.id == item }) return@change null
        fun mark(it: InboxItem) = if (it.id == item) it.copy(protected = at) else it
        i.copy(items = i.items.map(::mark), done = i.done.map(::mark))
    }

    /** Applies an Inbox change; null from [f] means the item was not found. */
    private fun change(id: Long, f: (Inbox) -> Inbox?) {
        val next = f(inbox) ?: return send(error(id, "not-found", "no such item"))
        inbox = next.copy(revision = inbox.revision + 1)
        reply(id, "inbox" to enc(inbox))
        if (watching) send(buildJsonObject { put("type", "inbox"); put("inbox", enc(inbox)) })
    }

    private fun capture(text: String, today: String): Capture {
        val words = text.split(" ").filter { it.isNotEmpty() }.toMutableList()
        var kind = ItemKind.TODO
        CAPTURE_KINDS[words.firstOrNull()?.lowercase()]?.let {
            kind = it
            words.removeAt(0)
        }
        var due: String? = null
        val at = words.indexOfFirst { it.lowercase() == "due" }
        if (at >= 0 && at + 1 < words.size) {
            due = day(words[at + 1].lowercase(), today)
            if (due != null) repeat(2) { words.removeAt(at) }
        }
        var workspace: String? = null
        words.removeAll { w ->
            if (workspace != null || !w.startsWith("#")) return@removeAll false
            val ws = workspaces.firstOrNull { it.name.lowercase() == w.drop(1).lowercase() } ?: return@removeAll false
            workspace = ws.name
            true
        }
        return Capture(kind, words.joinToString(" "), workspace, due)
    }

    private fun day(word: String, today: String): String? = try {
        when (word) {
            "today" -> today
            "tomorrow" -> LocalDate.parse(today).plusDays(1).toString()
            else -> LocalDate.parse(word).toString()
        }
    } catch (_: DateTimeParseException) {
        null
    }

    /** As the daemon counts: a Bot's item that ends Done, or is deleted while open. */
    private fun counted(counts: List<BotCount>, item: InboxItem, deleted: Boolean): List<BotCount> {
        val bot = item.bot ?: return counts
        val ws = item.workspace ?: return counts
        val old = counts.firstOrNull { it.workspace == ws && it.bot == bot } ?: BotCount(ws, bot, 0, 0)
        val new = if (deleted) old.copy(deleted = old.deleted + 1) else old.copy(done = old.done + 1)
        return counts.filter { it !== old } + new
    }

    private fun newId() = "d${nextItem++}"

    private fun reply(id: Long, vararg fields: Pair<String, JsonElement>) = send(buildJsonObject {
        fields.forEach { (k, v) -> put(k, v) }
        put("type", "reply")
        put("id", id)
    })

    private fun error(id: Long?, code: String, message: String) = buildJsonObject {
        put("type", "error")
        if (id != null) put("id", id)
        put("code", code)
        put("message", message)
    }

    private fun send(msg: JsonObject) = write(Frame.control(msg.toString()))

    private inline fun <reified T> enc(value: T): JsonElement = json.encodeToJsonElement(value)

    private companion object {
        const val CR: Byte = 13
        const val LF: Byte = 10

        /** Codex's copy key, Ctrl+O. */
        const val CODEX_COPY_KEY: Byte = 0x0f

        /** What Codex copies in the demo: its last message, in two lines. */
        const val CODEX_COPIED = "The session now refreshes before it expires.\nセッションは期限の前に更新されます。"
        val CAPTURE_KINDS = mapOf("reply" to ItemKind.REPLY, "read" to ItemKind.READ, "decide" to ItemKind.DECIDE)
        val BOT_NAME = Regex("[a-z0-9_-]{1,64}")

        const val DAY = 86_400L
        const val MAX_DELETE_DAYS = 3650L
        fun now() = System.currentTimeMillis() / 1000
        fun nowMs() = System.currentTimeMillis()
    }
}

private fun JsonObject.str(key: String) = (this[key] as? JsonPrimitive)?.contentOrNull

private fun JsonObject.long(key: String) = (this[key] as? JsonPrimitive)?.longOrNull

private fun JsonObject.names(key: String) = (this[key] as? JsonArray).orEmpty().mapNotNull { (it as? JsonPrimitive)?.contentOrNull }

internal fun agentLabels(branch: String, repo: String, dir: String) = mapOf(
    "muxa.kind" to "task", "muxa.role" to "agent", "muxa.branch" to branch, "muxa.repo" to repo, "muxa.dir" to dir,
    "muxa.workspace" to "app",
)

private fun standardContent(): DemoContent {
    // Distinct state times, so the lists show their order.
    val startMs = System.currentTimeMillis()
    fun minutesAgo(m: Long) = startMs - m * 60_000

    fun agent(id: String, branch: String, state: String, since: Long, app: String = "claude-code") = Terminal(
        id, branch, live = true, status = TerminalStatus(state, app),
        labels = agentLabels(branch, "/demo/app", "/demo/app-$branch"), cols = 80, rows = 24, stateSinceMs = since,
    )

    fun item(
        id: String,
        kind: ItemKind,
        title: String,
        note: String? = null,
        workspace: String? = "app",
        due: String? = null,
        source: String,
        terminal: String? = null,
        routine: RoutineRef? = null,
        place: ItemPlace? = null,
        links: List<ItemLink> = emptyList(),
        proposal: ItemProposal? = null,
        bot: String? = null,
        settingsProposal: SettingsProposal? = null,
        suggestion: ItemSuggestion? = null,
        category: String? = null,
        protected: Long? = null,
    ) = InboxItem(
        id, kind, title, note, workspace, due, created = 1_764_000_000, source = source, terminal = terminal, routine = routine,
        place = place, links = links, proposal = proposal, bot = bot, settingsProposal = settingsProposal, suggestion = suggestion,
        category = category, protected = protected,
    )

    fun routine(name: String, at: String?, last: RoutineLast?, schedule: String? = null, bot: String? = null) =
        Routine("app", name, enabled = true, at = at, timezone = at?.let { "Europe/Berlin" }, schedule = schedule, last = last, bot = bot)

    val scan = RoutineRef("app", "scan")
    val news = RoutineRef("app", "morning-news")
    val briefing = RoutineRef("app", "morning-briefing")

    val everyRoutine = listOf("dependency-digest", "nightly-backup", "release-notes")
    return DemoContent(
        terminals = listOf(
            // Codex, which copies its last message on Ctrl+O.
            agent("t1", "fix-login", "working", minutesAgo(25), app = "codex"),
            agent("t2", "docs-audit", "blocked", minutesAgo(4)),
            Terminal("t3", "shell", live = true, cols = 80, rows = 24),
            // No name and no labels: a terminal muxa did not start, as the Other terminals show it.
            Terminal("t4", live = true, cols = 80, rows = 24),
            // fix-login's shell (ADR 0079).
            Terminal(
                "t6", "fix-login-sh", live = true, cols = 80, rows = 24,
                labels = mapOf("muxa.kind" to "task", "muxa.role" to "shell", "muxa.workspace" to "app", "muxa.dir" to "/demo/app-fix-login"),
            ),
            // A talk with pr-watch (ADR 0083); d12 is its proposal.
            Terminal(
                "t7", "Talk to pr-watch", live = true, status = TerminalStatus("done", "claude-code"), cols = 80, rows = 24,
                stateSinceMs = minutesAgo(90),
                labels = mapOf(
                    "muxa.kind" to "task", "muxa.role" to "agent", "muxa.workspace" to "app", "muxa.bot" to "pr-watch",
                    "muxa.title" to "Talk to pr-watch", "muxa.dir" to TALK_DIR,
                    "muxa.places" to """[{"kind":"folder","path":"$TALK_DIR"}]""",
                ),
            ),
            // A Task of the Personal Workspace, in a folder.
            Terminal(
                "t5", "plan-the-trip", live = true, status = TerminalStatus("done", "claude-code"), cols = 80, rows = 24,
                stateSinceMs = minutesAgo(12),
                // It started on Codex while Personal's Claude logins were full (ADR 0113).
                labels = mapOf(
                    "muxa.kind" to "task", "muxa.role" to "agent", "muxa.workspace" to "Personal",
                    "muxa.title" to "Plan the trip", "muxa.dir" to PERSONAL_TASK_DIR,
                    "muxa.agent" to "codex", "muxa.fallback" to PAUSED_AT.toString(),
                    "muxa.places" to """[{"kind":"folder","path":"$PERSONAL_TASK_DIR"}]""",
                ),
            ),
            // A run of pr-watch's Routine scan (ADR 0086).
            Terminal(
                "t8", live = true, status = TerminalStatus("working", "claude-code"), cols = 80, rows = 24,
                stateSinceMs = minutesAgo(10),
                labels = mapOf(
                    "muxa.kind" to "routine", "muxa.role" to "agent", "muxa.workspace" to "app", "muxa.bot" to "pr-watch",
                    "muxa.routine" to "scan", "muxa.dir" to "/demo/runs/scan",
                ),
            ),
        ),
        screens = mapOf(
            "t1" to "● Reading src/auth/session.ts\r\n● Editing src/auth/session.ts\r\n  The session now refreshes before it expires.\r\n",
            "t2" to "● The README links three pages that moved.\r\n\r\n  Allow edits to README.md? (y/n) ",
            "t3" to "$ ",
            "t4" to "$ ",
            "t6" to "~/demo/app-fix-login $ ",
            "t7" to "› Every night, list the PRs nobody touched for a week.\r\n\r\n" +
                "● I wrote a proposal: a nightly-sweep Routine, turned off. Apply it from the bar above or the Inbox.\r\n",
            "t8" to "● Listing the PRs that wait for review\r\n",
        ),
        inbox = listOf(
            item("d1", ItemKind.REVIEW, "Review fix-login", note = "Draft PR #42: refresh the session before it expires.", source = "task", terminal = "t1")
                .copy(
                    files = listOf("PLAN.md", "screenshots/login.png", "design/login.html", "test-results.txt"),
                    links = listOf(ItemLink("https://github.com/example/app/pull/42", "PR 42")),
                ),
            item("d2", ItemKind.REPLY, "Reply to Anna about the launch date", workspace = "Personal", due = "2026-11-27", source = "capture"),
            item(
                "d3", ItemKind.DECIDE, "Upgrade the database to Postgres 17?",
                note = "Two extensions need a new version first:\n\n- `pgvector` 0.8\n- `postgis` 3.5\n\n" +
                    "**Plan:** upgrade them, then the database. See the [release notes](https://www.postgresql.org/docs/17/release-17.html).",
                source = "routine",
            ),
            item(
                "d4", ItemKind.READ, "Weekly dependency digest", note = "3 updates, 1 security fix.", source = "routine",
                routine = RoutineRef("app", "dependency-digest"), category = "Work",
            ),
            item("d5", ItemKind.FAILED, "nightly-backup failed", note = "gh login expired.", source = "routine", routine = RoutineRef("app", "nightly-backup")),
            item("d6", ItemKind.TODO, "Renew the domain", workspace = "Personal", due = "2026-12-01", source = "capture"),
            item("d8", ItemKind.REVIEW, "Review docs-audit", note = "Two links still to check.", source = "task", terminal = "t2"),
            item(
                "d9", ItemKind.TODO, "Resume: Tidy the release notes",
                note = "From the old muxa. Resume Task starts the agent where it worked.", source = "v1",
                place = ItemPlace("app", "/demo/tasks/tidy-the-release-notes-t-1a2b3c"),
            ),
            item(
                "d10", ItemKind.DECIDE, "Approve the vite 6.1 bump?", note = "CI passed. The changelog lists no breaking change.",
                source = "routine", routine = scan, bot = "pr-watch",
                links = listOf(ItemLink("https://github.com/example/app/pull/57", "PR #57: bump vite to 6.1")),
                proposal = ItemProposal("review-approve", "example/app#57", "CI passed and the changelog lists no breaking change. Approving."),
            ),
            item(
                "d11", ItemKind.REPLY, "Answer Sam on PR #61", note = "Sam asks why the retry waits 30 s.", due = "2026-11-26",
                source = "routine", routine = scan, bot = "pr-watch",
                links = listOf(ItemLink("https://github.com/example/app/pull/61")),
            ),
            item(
                "d12", ItemKind.DECIDE, "pr-watch proposes: a nightly sweep",
                note = "- routine-add nightly-sweep (off)\n- bot-update pr-watch\n", source = "task", bot = "pr-watch", terminal = "t7",
                settingsProposal = SettingsProposal("1", NIGHTLY_SWEEP_OPS),
            ),
            item(
                "d13", ItemKind.TODO, "Look at the flaky login test", workspace = null, source = "capture",
                suggestion = ItemSuggestion(
                    workspace = "app", due = "2026-11-28", note = "It failed twice on CI this week.",
                    taskGoal = "Find why the login test fails now and then, and fix it.", bot = "pr-watch",
                ),
            ),
            // A Routine that has since been removed: its items keep their last category (ADR 0118).
            item(
                "d14", ItemKind.READ, "Rust 1.92 is out", note = "Faster builds and a new lint.", source = "routine",
                routine = news, category = "News", protected = 1_764_000_000,
            ),
            item("d15", ItemKind.READ, "A new SQLite release", note = "Bug fixes only.", source = "routine", routine = news, category = "News"),
            // A work briefing and a capture to read, so News, briefings and plain reads show side by side.
            item(
                "d16", ItemKind.READ, "Morning briefing", note = "Two meetings moved; the launch review is at 15:00.",
                source = "routine", routine = briefing, category = "Chief of Staff",
            ),
            item("d17", ItemKind.READ, "Notes from the design review", source = "capture"),
        ),
        routines = listOf(
            routine("dependency-digest", "09:00", RoutineLast(1_764_000_000, ok = true, published = 1)),
            routine("nightly-backup", "02:00", RoutineLast(1_764_000_000, ok = false, reason = "gh login expired.")),
            routine("release-notes", null, null),
            // t8 runs it.
            routine("scan", "09:00", RoutineLast(1_764_000_000, ok = true, published = 2), schedule = SCAN_SCHEDULE, bot = "pr-watch")
                .copy(nextDue = 1_764_001_800, runningSince = 1_764_000_000),
        ),
        workspaces = listOf(
            Workspace(
                "app", "/demo", listOf("app", "docs"), agent = "claude",
                loop = WorkspaceLoop(LoopChecks.List(listOf("make test", "make lint"))),
                connections = listOf(
                    WorkspaceConnection("github", isDefault = true, usedBy = UsedBy(routines = everyRoutine), lastUsed = 1_764_000_000),
                    WorkspaceConnection("linear", isDefault = true, usedBy = UsedBy(routines = everyRoutine), lastUsed = 1_763_990_000),
                ),
                mcp = listOf(WorkspaceMcp("docs", isDefault = true, usedBy = UsedBy(routines = everyRoutine), lastUsed = 1_764_000_000)),
                branches = mapOf("app" to "main", "docs" to "main"),
            ),
            Workspace("Personal", "/demo/personal", emptyList(), agent = "claude", projects = listOf(launch)),
        ),
        files = mapOf(
            ReaderKind.DOCS to listOf(
                DemoFile(ReaderEntry("PLAN.md"), ReaderContent("PLAN.md", text = DEMO_PLAN)),
                DemoFile(
                    ReaderEntry(".muxa/TASK.md"),
                    ReaderContent(".muxa/TASK.md", text = "# fix-login\n\nRefresh the session before it expires.\n"),
                ),
                DemoFile(
                    ReaderEntry("output/qa/report.md", ignored = true),
                    ReaderContent("output/qa/report.md", text = DEMO_QA_REPORT),
                ),
                DemoFile(ReaderEntry("design/login.html"), ReaderContent("design/login.html", text = DEMO_LOGIN_DESIGN)),
                DemoFile(ReaderEntry("design/slides.html"), ReaderContent("design/slides.html", text = DEMO_SLIDES)),
                // An output, not a listed document.
                DemoFile(ReaderEntry("test-results.txt"), ReaderContent("test-results.txt", text = "12 passed\n0 failed\n")),
            ),
            ReaderKind.CHANGES to listOf(
                DemoFile(
                    ReaderEntry("src/auth/session.ts", status = "modified", added = 2, removed = 1),
                    ReaderContent("src/auth/session.ts", text = DEMO_DIFF),
                ),
            ),
            ReaderKind.IMAGES to listOf(
                DemoFile(ReaderEntry("screenshots/login.png", size = 178), ReaderContent("screenshots/login.png", data = DEMO_LOGIN_SHOT)),
            ),
        ),
        chats = mapOf(
            "t7" to ChatUpdate(
                reset = true,
                entries = listOf(
                    ChatEntry("u1", "user", "Every night, list the PRs nobody touched for a week."),
                    ChatEntry("a1", "assistant", "I wrote a proposal: a **nightly-sweep** Routine, turned off. Apply it from the bar above or the Inbox."),
                ),
            ),
            "t1" to ChatUpdate(
                reset = true,
                entries = listOf(
                    ChatEntry("u1", "user", "Refresh the session before it expires."),
                    ChatEntry("a1", "assistant", "I'll schedule the refresh **60 s** early."),
                    ChatEntry("t:1", "tool", tool = ChatTool("Edit", "src/auth/session.ts", result = "Updated.")),
                ),
            ),
            "t2" to ChatUpdate(
                reset = true,
                entries = listOf(
                    ChatEntry("u1", "user", "Fix the README links."),
                    ChatEntry("a1", "assistant", "Three pages moved. I'll update the links."),
                    ChatEntry("t:1", "tool", tool = ChatTool("Edit", "README.md")),
                ),
                prompt = ChatPrompt("t:1", "permission", options = listOf(ChatOption("Allow", "y"), ChatOption("Deny", "n", cancel = true))),
            ),
        ),
        losesWork = mapOf("d8" to "branch docs-audit in /demo/app-docs-audit has uncommitted changes"),
        settings = DEMO_SETTINGS,
        // pr-watch's runs added d10 and d11 today, as the host counts them (ADR 0086).
        botCounts = listOf(BotCount("app", "pr-watch", done = 4, deleted = 1, day = LocalDate.now().toString(), added = 2)),
        said = mapOf(
            "t1" to listOf(
                ThreadEntry(0, "reply", "The refresh is still late on a slow network.\nUse a 60 s margin.\nKeep one timer."),
                ThreadEntry(
                    0, "review",
                    """
                    ## What changed

                    - The refresh runs **60 s** early.
                    - `session.ts` keeps one timer.

                    | Check | Result |
                    |---|---|
                    | Login tests | 12 passed |

                    ```
                    make test
                    ```

                    See [PR 42](https://github.com/example/app/pull/42).
                    """.trimIndent(),
                ),
            ),
            // Long, so that a Thread's History folds.
            "t9" to listOf(
                ThreadEntry(0, "reply", "Use the errors the API already returns."),
                ThreadEntry(0, "review", "The error codes are listed in `docs/errors.md`."),
                ThreadEntry(0, "reply", "Add the rate limit."),
                ThreadEntry(0, "review", "The rate limit is `429` with `Retry-After`."),
                ThreadEntry(0, "reply", "Is every endpoint in the list?"),
                ThreadEntry(0, "review", "All 14 endpoints are there."),
                ThreadEntry(0, "reply", "Good. Write the review request."),
                ThreadEntry(0, "review", "## Review request\n\nEach point needs an answer from the API team.\n\n1. Are the error codes final?\n2. Is `429` sent before or after the login check?\n3. Does `Retry-After` count seconds?\n4. Can a page hold more than 100 rows?\n5. Does the cursor end after a day?\n6. Are dates always in UTC?\n7. Is an empty list `200` or `204`?\n8. Can a client send its own request id?\n9. Which fields can be null?\n10. Is the old path still answered?\n11. Who approves a new field?\n12. When does the beta end?"),
                ThreadEntry(0, "reply", "Wait for the API review."),
            ),
        ),
        paused = listOf(
            Paused(
                Terminal(
                    "t9", "api-review", live = false, cols = 80, rows = 24, stateSinceMs = PAUSED_AT * 1000,
                    labels = agentLabels("api-review", "/demo/app", "/demo/app-api-review") + ("muxa.title" to "Wait for the API review"),
                ),
                pausedAt = PAUSED_AT,
            ),
        ),
        subscriptions = demoUsage(System.currentTimeMillis() / 1000),
        tokenUsage = demoTokens(LocalDate.now().toString()),
        host = HostInfo("de300000000000000000000000000001", "Demo"),
    )
}

/** Today's tokens: the Tasks' folders are the demo agents' `muxa.dir`. */
private fun demoTokens(day: String) = TokenUsage(
    day,
    workspaces = listOf(
        WorkspaceTokens("app", input = 1_200_000, cached = 9_400_000, output = 84_000),
        WorkspaceTokens("Personal", input = 310_000, cached = 1_900_000, output = 22_000),
    ),
    tasks = listOf(
        TaskTokens("app", "/demo/app-fix-login", "app-fix-login", input = 640_000, cached = 5_100_000, output = 41_000),
        TaskTokens("app", "/demo/runs/dependency-digest", "dependency-digest", input = 220_000, cached = 1_300_000, output = 9_000),
    ),
)

private const val SCAN_SCHEDULE = "*/30 9-18 * * 1-5"

/** When the demo's paused Task was paused, Unix seconds. */
private const val PAUSED_AT = 1_764_000_000L

/** The Project of the demo's Personal Workspace. */
private val launch get() = ProjectSpec("Launch", "The launch: dates, letters and the checklist")

/** The folder of the demo's Personal Task. */
private const val PERSONAL_TASK_DIR = "/demo/personal/tasks/plan-the-trip"

/** The folder of the demo's talk with pr-watch. */
private const val TALK_DIR = "/demo/tasks/talk-to-pr-watch"

/** The shell commands only pr-watch may run (ADR 0088). */
private val PR_WATCH_COMMANDS = listOf("gh pr list:*")

/** What pr-watch proposed in a talk: an off Routine of its own, and a description that names CI. */
private val NIGHTLY_SWEEP_OPS = listOf(
    SettingsOp.RoutineAdd(
        "app",
        RoutineSpec("nightly-sweep", at = "02:00", timezone = "Europe/Berlin", instructions = "routines/nightly-sweep.md", enabled = false, bot = "pr-watch"),
        "Close the stale PRs of example/app.\n",
    ),
    // A bot-update replaces the whole Bot, so it keeps the commands it already has.
    SettingsOp.BotUpdate("app", BotSpec("pr-watch", "Watches the app's open PRs and their CI", commands = PR_WATCH_COMMANDS)),
)

private val DEMO_QA_REPORT = """
    # QA report

    - [x] A session refreshes 60 s before it expires.
    - [x] A failed refresh retries once.

""".trimIndent()

private val DEMO_PLAN = """
    # Plan

    1. Refresh the session 60 s before it expires.
    2. Retry once when the refresh fails.
    3. Add a test for a session that expired while the app slept.

    The goal is in [the Task](.muxa/TASK.md).

""".trimIndent()

private val DEMO_DIFF = """
    diff --git a/src/auth/session.ts b/src/auth/session.ts
    --- a/src/auth/session.ts
    +++ b/src/auth/session.ts
    @@ -10,3 +10,4 @@ export function schedule(session: Session) {
    -  const at = session.expiresAt;
    +  const margin = 60_000;
    +  const at = session.expiresAt - margin;
       timer = setTimeout(refresh, at - Date.now());

""".trimIndent()

/** A 1×1 PNG. */
/** A login screen, 120 x 200. */
private const val DEMO_LOGIN_SHOT =
    "iVBORw0KGgoAAAANSUhEUgAAAHgAAADIAgMAAABewM00AAAADFBMVEX////o7PJAbtyMlqVyrGceAAAAYUlEQVR42u3WKw7AIBBFUUxNDVur6f6qZ3XsABxJG4KD+fQee93kiUn3VCKby8B+0pHJZHKMDFdyfSmGMkw5xu/z5SH3jSlkr1djqYpLVcks9U9OGXrC5M/DujWHOyqAdRrz3PyDeYNMhAAAAABJRU5ErkJggg=="
private const val DEMO_LOGIN_DESIGN =
    "<!doctype html><title>Login</title><style>body{font:16px system-ui;margin:24px;color:#1d2433}button{background:#406edc;color:#fff;border:0;border-radius:8px;padding:12px 20px}</style><h1>Stay signed in</h1><p>The session refreshes 60 s early. The user sees no dialog.</p><p><label>Email <input value=\"anna@example.com\"></label></p><button>Continue</button>"

/** A page with its own use of the arrow keys. */
private const val DEMO_SLIDES =
    "<!doctype html><title>Slides</title><style>body{font:24px system-ui;margin:24px;color:#1d2433}</style><h1>Slide 1</h1><p>Sign in once, stay signed in.</p><script>let n=1;addEventListener(\"keydown\",e=>{n+=e.key===\"ArrowRight\"?1:e.key===\"ArrowLeft\"&&n>1?-1:0;document.querySelector(\"h1\").textContent=\"Slide \"+n})</script>"

/** The limits the demo's agents last reported (ADR 0103): one near its 5-hour limit, one never used yet. */
private fun demoUsage(now: Long): List<SubscriptionUsage> {
    val hours = { h: Double -> now + (h * 3600).toLong() }
    return listOf(
        SubscriptionUsage(
            "claude-personal", "claude-code", "Max 20x",
            listOf(UsageWindow(300, 82, hours(3.0)), UsageWindow(10_080, 31, hours(60.0))), now - 240,
        ),
        SubscriptionUsage("claude-spare", "claude-code", "Max 5x"),
        SubscriptionUsage(
            "chatgpt", "codex", "Plus",
            listOf(UsageWindow(300, 18, hours(1.5)), UsageWindow(10_080, 41, hours(90.0))), now - 720,
        ),
    )
}

/** The demo's Library (ADR 0112): one skill of the user's and one of app's, Personal's memory, and one commit to push. */
private val DEMO_LIBRARY = SettingsLibrary(
    SettingsLibrary.DEFAULT_PATH,
    exists = true,
    remoteSync = true,
    remote = "git@example.com:me/library.git",
    lastSync = PAUSED_AT,
    ahead = 1,
    instructions = "Answer briefly.\n",
    skills = listOf(
        LibrarySkill("spec-qa", "Check acceptance criteria in the running app"),
        LibrarySkill("release-notes", "Write the release notes of a tag", workspace = "app", codex = LibrarySkill.INDEX),
    ),
    workspaces = listOf(
        LibraryWorkspace("Personal", instructions = "", memoryFiles = 2, memoryBytes = 812, memoryLines = 4),
        LibraryWorkspace("app", instructions = "Run make check before a commit.\n", memoryFiles = 5, memoryBytes = 14_200, memoryLines = 212),
    ),
)

/** The demo's `workspaces.toml` and `routines.toml`, as `settings` shows them; the secret is only "set". */
private val DEMO_SETTINGS = Settings(
    revision = "1",
    workspaces = listOf(
        SettingsWorkspace(
            "app", "/demo", listOf("app", "docs"),
            agent = SettingsAgent("claude", listOf(EnvKey("CLAUDE_CONFIG_DIR", true))),
            botsOnCodex = BotsOnCodex(runs = false, why = "the Workspace has no Codex fallback"),
            loop = WorkspaceLoop(LoopChecks.List(listOf("make test", "make lint"))),
            routinesEnabled = true,
            botRules = BotRules(allow = listOf("WebSearch", "WebFetch"), deny = listOf("Bash")),
            connections = listOf(
                SettingsConnection("github", "GITHUB_TOKEN", "demo@example.com", "read", secret = SecretState.SET),
            ),
            mcp = listOf(
                McpSpec("docs", command = "npx", args = listOf("-y", "docs-mcp")),
                McpSpec("notes", url = "https://notes.example/mcp", enabled = false),
            ),
            routines = listOf(
                SettingsRoutine(
                    "dependency-digest", at = "09:00", timezone = "Europe/Berlin", instructions = "routines/dependency-digest.md",
                    instructionsText = "List the dependency updates of the week.\n", category = "Work",
                ),
                SettingsRoutine(
                    "scan", schedule = SCAN_SCHEDULE, timezone = "Europe/Berlin", instructions = "routines/scan.md",
                    instructionsText = "Look at the open PRs of example/app since the last run.\n", bot = "pr-watch", readOnly = true,
                ),
            ),
            bots = listOf(
                SettingsBot(
                    "pr-watch", "Watches the app's open PRs",
                    soulText = "You watch the open PRs of example/app.\nPropose a review only when CI passed. Write short items.\n",
                    memoryText = "- Sam reviews the auth code.\n- Dependabot PRs merge on Fridays.\n",
                    memoryVersions = 2,
                    commands = PR_WATCH_COMMANDS,
                    memoryHistory = listOf(MemoryVersion(1, 1_764_000_240), MemoryVersion(2, 1_763_913_600)),
                ),
            ),
        ),
        SettingsWorkspace(
            "Personal", "/demo/personal", agent = SettingsAgent("claude", fallback = SettingsAgent.FALLBACK_CODEX),
            routines = listOf(
                SettingsRoutine(
                    "weekly-review", at = "18:00", timezone = "Europe/Berlin", instructions = "routines/weekly-review.md",
                    instructionsText = "Sum up the week's Done items.\n",
                ),
            ),
            subscriptions = listOf("claude-personal", "claude-spare", "chatgpt"),
            botsOnCodex = BotsOnCodex(runs = true),
            projects = listOf(launch),
        ),
    ),
    workers = listOf(WorkerSpec("reviewer", "Reviews diffs", "claude-code")),
    assistant = SettingsAssistant(
        enabled = true,
        soulText = "Sort what I capture. Name the Workspace and a due date only when the item says so.\n",
        memoryText = "- Items about the login go to app.\n",
    ),
    subscriptions = listOf(
        SubscriptionSpec("claude-personal", "claude-code", "~/.claude", plan = "Max 20x"),
        SubscriptionSpec("claude-spare", "claude-code", "~/.claude-spare", plan = "Max 5x"),
        SubscriptionSpec("chatgpt", "codex", "~/.codex", plan = "Plus"),
    ),
    // app's env names its own Claude login: onboarding offers to adopt it.
    foundLogins = listOf(FoundLogin("claude-code", workspace = "app")),
    build = SettingsBuild(dir = "/Volumes/Build/muxa", dirFound = true, extraPaths = listOf("out")),
    library = DEMO_LIBRARY,
)

private const val MAX_SHELLS = 3

// The wire `Workspace.agent` of Claude Code, the only agent with Claude in Chrome.
private const val CLAUDE = "claude"
private const val CHROME_REFUSAL = "Claude in Chrome is for Claude Code only; turn it off, or start the Task on Claude Code"
