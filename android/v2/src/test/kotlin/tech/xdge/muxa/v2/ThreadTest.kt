package tech.xdge.muxa.v2

import kotlinx.coroutines.delay
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import kotlinx.serialization.json.Json
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import kotlin.time.Duration.Companion.milliseconds
import kotlin.time.Duration.Companion.seconds

/** Threads (ADR 0123) on the demo server. */
class ThreadTest {
    @Test
    fun aTaskJoinsAThreadAndTheLastOneClosesIt() = runBlocking {
        withTimeout(10_000) {
            val c = V2Client.open(DemoChannel(), "test")
            val (one, _) = c.startTask("app", "One", goal = "Fix it")
            val mine = c.threads(5.seconds)!!.first()
            assertEquals(listOf(one.id), mine.tasks.map { it.terminal })
            val (two, _) = c.startTask("app", "Two", thread = mine.id)
            c.inbox(V2Request.CloseTask(one.id))
            assertFalse(c.thread(mine.id).thread.done)
            c.inbox(V2Request.CloseTask(two.id))
            val record = c.thread(mine.id)
            assertTrue(record.thread.done)
            assertEquals(listOf("task", "task", "closed", "closed"), record.log.map { it.kind })
            c.setThread(mine.id, done = false)
            assertFalse(c.threads(5.seconds)!!.first().done)
            c.close()
        }
    }

    /** Done closes the Tasks (ADR 0131), and asks before it stops an agent. */
    @Test
    fun aDoneThreadClosesItsTasksAfterItAsks() = runBlocking {
        withTimeout(10_000) {
            val c = V2Client.open(DemoChannel(), "test")
            val (one, _) = c.startTask("app", "One")
            val mine = c.threads(5.seconds)!!.first()
            val refused = runCatching { c.setThread(mine.id, done = true) }.exceptionOrNull() as V2Error.Refused
            assertEquals("would-lose-work", refused.code)
            assertTrue(refused.message!!.startsWith("\"One\": its agent still works"))
            assertTrue(c.terminals().any { it.id == one.id })
            assertFalse(c.thread(mine.id).thread.done)
            c.setThread(mine.id, done = true, force = true)
            assertTrue(c.terminals().none { it.id == one.id })
            val record = c.thread(mine.id)
            assertTrue(record.thread.done && record.thread.tasks.all { it.closed })
            assertEquals(listOf("task", "closed"), record.log.map { it.kind })
            c.setThread(mine.id, done = false)
            assertTrue(c.terminals().none { it.id == one.id })
            c.close()
        }
    }

    /** A Project (ADR 0126) comes from the request or the repo, and a Thread can move. */
    @Test
    fun aThreadBelongsToAProject() = runBlocking {
        withTimeout(10_000) {
            val c = V2Client.open(DemoChannel(), "test")
            val add = { p: ProjectSpec -> SettingsOp.ProjectAdd("app", p) }
            c.settingsUpdate(c.settings().revision, listOf(add(ProjectSpec("Shop", repos = listOf("app"))), add(ProjectSpec("Tax"))))
            assertEquals(listOf("Shop", "Tax"), c.workspaces().first().projects.map { it.name })
            c.startTask("app", "Cart", places = listOf(PlaceSpec.Branch("app", "cart")))
            val cart = c.threads(5.seconds)!!.first()
            assertEquals("Shop", cart.project)
            c.startTask("app", "Invoices", project = "Tax")
            assertEquals("Tax", c.threads(5.seconds)!!.first().project)
            c.moveThread(cart.id, null)
            assertEquals(null, c.thread(cart.id).thread.project)
            assertTrue(runCatching { c.moveThread(cart.id, "Gone") }.isFailure)
            c.close()
        }
    }

    /** A plan (ADR 0125) starts nothing before the user approves the one they saw. */
    @Test
    fun aPlanStartsAfterItsApproval() = runBlocking {
        withTimeout(10_000) {
            val c = V2Client.open(DemoChannel(), "test")
            c.workspaceMessage("Plan the passkey login.", "app")
            val item = c.inbox().items.first()
            val id = item.thread!!
            assertEquals(ItemKind.DECIDE to null, item.kind to item.terminal)
            c.inbox(V2Request.InboxRequestChanges(item.id, "Smaller steps"))
            val plan = c.thread(id).thread.plan!!
            assertEquals("proposed" to 2, plan.state to plan.revision)
            assertTrue(c.thread(id).thread.tasks.isEmpty())
            assertTrue(runCatching { c.approvePlan(id, 1) }.isFailure)
            c.approvePlan(id, 2)
            val thread = c.thread(id).thread
            assertEquals(listOf("working", "waiting"), thread.plan!!.steps.map { it.state })
            assertEquals(listOf(thread.plan!!.steps[0].terminal), thread.tasks.map { it.terminal })
            assertTrue(c.inbox().items.none { it.thread == id })
            c.stopPlan(id)
            assertEquals("stopped", c.thread(id).thread.plan!!.state)
            c.close()
        }
    }

    /** The Workspace Bot (ADR 0124): the first message starts it and a Task, the next one about the Thread goes to that Task. */
    @Test
    fun aMessageStartsATaskAndTheNextOneChangesIt() = runBlocking {
        withTimeout(10_000) {
            val c = V2Client.open(DemoChannel(), "test")
            assertEquals(emptyList<WorkspaceBot>(), c.workspaceBots(5.seconds))
            val bot = c.workspaceMessage("The login fails after an hour.", "app")
            assertTrue(bot.isWorkspaceBot)
            val started = c.workspaceBots(5.seconds)!!.first().actions.single()
            assertEquals("start-task" to null, started.kind to started.error)
            assertTrue(c.thread(started.thread!!).thread.tasks.first().byBot)

            assertEquals(bot.id, c.workspaceMessage("Add a test.", "app", started.thread).id)
            val actions = c.workspaceBots(5.seconds)!!.first().actions
            assertEquals(listOf("start-task", "reply"), actions.map { it.kind })
            assertEquals(started.terminal, actions[1].terminal)
            assertEquals(listOf("task", "message", "message", "bot-reply"), c.thread(started.thread!!).log.map { it.kind })
            assertEquals(listOf("user", "assistant", "user", "assistant"), c.chatOpen(bot.id).second.entries.map { it.kind })
            c.close()
        }
    }

    /** Images of a message to a Bot (ADR 0134): the host keeps them until the message goes. */
    @Test
    fun aBotGetsTheImagesOfAMessage() = runBlocking {
        withTimeout(10_000) {
            val c = V2Client.open(DemoChannel(), "test")
            assertEquals(BotTakes.FILES, c.workspaceBotList(5.seconds)!!.second)
            val image = c.messageImage(byteArrayOf(1), "login.png")
            assertTrue(image.startsWith("login-") && image.endsWith(".png"))
            val bot = c.workspaceMessage("It is cut off.", "app", images = listOf(image))
            assertEquals("It is cut off.\n\nImage: .muxa/uploads/$image", c.chatOpen(bot.id).second.entries.first().text)

            val asks = c.fileMessage("Tidy up somewhere", listOf(image))
            assertEquals("choose" to listOf(image), asks.state to asks.images)
            assertTrue(c.sendFiling(asks.id, FilingPlace("app")).isSent)
            assertTrue(runCatching { c.workspaceMessage("x", "app", images = listOf("gone.png")) }.isFailure)
            c.close()

            for (takes in BotTakes.entries) {
                val host = V2Client.open(DemoChannel(DemoContent.STANDARD.copy(botTakes = takes)), "test")
                assertEquals(takes, host.workspaceBotList(5.seconds)!!.second)
                host.close()
            }
        }
    }

    /** The Bot's answer is unread where the user wrote until they open that place (ADR 0141). */
    @Test
    fun anAnswerIsUnreadUntilItsPlaceIsOpened() = runBlocking {
        withTimeout(10_000) {
            val c = V2Client.open(DemoChannel(DemoContent.STANDARD.copy(botThinks = 50.milliseconds)), "test")
            suspend fun talks() = c.workspaceBots(5.seconds)!!.firstOrNull()?.talks.orEmpty()
            c.workspaceMessage("What is left?", "app", project = "Launch")
            c.workspaceMessage("And here?", "app", thread = "th1", project = "Launch")
            assertEquals(listOf(BotTalk("Launch", state = "working"), BotTalk(thread = "th1", state = "queued")), talks())
            val answered = listOf(BotTalk("Launch", state = "unread"), BotTalk(thread = "th1", state = "unread"))
            while (talks() != answered) delay(5)
            c.workspaceRead("app", project = "Launch")
            assertEquals(answered.drop(1), talks())
            c.workspaceRead("app", thread = "th1")
            assertEquals(emptyList<BotTalk>(), talks())
            c.close()
        }
    }

    @Test
    fun aHostBeforeTalksAndAStateFromANewerOneStillDecode() {
        assertEquals(emptyList<BotTalk>(), Json.decodeFromString<WorkspaceBot>("""{"workspace":"app","actions":[]}""").talks)
        val newer = Json.decodeFromString<WorkspaceBot>("""{"workspace":"app","talks":[{"state":"dreaming"},{"project":"P","state":"waiting"}]}""")
        assertEquals(listOf(null, BotTalkState.WAITING), newer.talks.map { it.known })
    }

    /** A Project's Chat shows only its own actions, also when newer ones are elsewhere (ADR 0141). */
    @Test
    fun aProjectShowsItsOwnActions() {
        fun act(title: String, thread: String? = null, project: String? = null) =
            WorkspaceBotAction(0, "start-task", title, thread, project = project)
        val actions = listOf(
            act("m1", "m"), act("m2", "m"), act("refused", project = "muxa"), act("m3", "m"), act("free", "f"),
            act("j1", "j"), act("j2", "j"), act("j3", "j"), act("unknown"),
        )
        fun threads(m: String) = listOf("m" to m, "j" to "Jewelry", "f" to null).map { (id, project) -> WorkThread(id, "app", id, created = 0, project = project) }
        fun titles(scope: BotScope, m: String = "muxa") = actions.newest(3, scope, threads(m)).map { it.title }
        assertEquals(listOf("m3", "refused", "m2"), titles(BotScope.Project("muxa")))
        assertEquals(listOf("j3", "j2", "j1"), titles(BotScope.Project("Jewelry")))
        assertEquals(listOf("free"), titles(BotScope.Project(null)))
        assertEquals(listOf("m3", "m2", "m1"), titles(BotScope.Thread("m")))
        assertEquals(listOf("unknown", "j3", "j2"), titles(BotScope.Workspace))
        // Moved to another Project, its actions move with it.
        assertEquals(listOf("refused"), titles(BotScope.Project("muxa"), m = "Jewelry"))
    }

    /** A message without a place (ADR 0128): the host sends it, or the user picks. */
    @Test
    fun aMessageFindsItsPlace() = runBlocking {
        withTimeout(10_000) {
            val c = V2Client.open(DemoChannel(), "test")
            assertEquals(emptyList<Filing>(), c.filings(5.seconds))
            val sent = c.fileMessage("Write the launch letter")
            assertEquals(true to FilingPlace("Personal", "Launch"), sent.isSent to sent.place)
            assertEquals("Launch", c.threads(5.seconds)!!.first().project)

            val asks = c.fileMessage("Tidy up somewhere")
            assertEquals("choose" to listOf("app", "Personal"), asks.state to asks.choices.map { it.workspace })
            val picked = c.sendFiling(asks.id, FilingPlace("app"))
            assertTrue(picked.isSent && picked.terminal != null && picked.choices.isEmpty())
            assertEquals("app", c.threads(5.seconds)!!.first().workspace)
            c.dropFiling(asks.id)
            assertEquals(listOf(sent.id), c.filings(5.seconds)!!.map { it.id })
            assertTrue(runCatching { c.sendFiling("gone", FilingPlace("app")) }.isFailure)
            c.close()
        }
    }

    /** A new Thread goes where the user wrote the message. */
    @Test
    fun aMessageKeepsItsProject() = runBlocking {
        withTimeout(10_000) {
            val c = V2Client.open(DemoChannel(), "test")
            c.workspaceMessage("Write to the press", "Personal", project = "Launch")
            assertEquals("Launch", c.threads(5.seconds)!!.first().project)
            c.close()
        }
    }

    /** The Bot's answer to one message, also to the one that started it. */
    @Test
    fun theAnswerToAMessageIsTheLastTextBeforeTheNextOne() {
        val first = listOf(
            ChatEntry("1", "user", "Read .muxa/bot.md."), ChatEntry("2", "assistant", "Looking."),
            ChatEntry("3", "tool"), ChatEntry("4", "assistant", "Started it."),
        )
        assertEquals("Started it.", first.answerTo("Fix the login"))
        val more = first + ChatEntry("5", "user", "Add a test")
        assertEquals(null, more.answerTo("Add a test"))
        assertEquals(null, more.answerTo("Not there yet"))
        assertEquals("Done.", (more + ChatEntry("6", "assistant", "Done.")).answerTo("Add a test"))
    }

    /** The outputs of a review open from its Thread, also after Approve (ADR 0132). */
    @Test
    fun aThreadsOutputsOpenAfterItsTaskClosed() = runBlocking {
        withTimeout(10_000) {
            val c = V2Client.open(DemoChannel(), "test")
            val record = c.thread("th1")
            val outputs = record.newestOutputs.first()
            assertEquals("t1" to "PR 42", outputs.terminal to outputs.links.first().title)
            assertEquals("review", record.lastWord()?.kind)
            assertEquals(null, record.lastWord("t9"))
            c.inbox(V2Request.InboxApprove("d1"))
            assertEquals(4, outputs.files.size)
            outputs.files.forEach { path ->
                val file = c.threadOutput("th1", "t1", path)
                assertTrue(if (OutputKind.of(path) == OutputKind.IMAGE) file.bytes != null else file.text != null)
            }
            assertTrue(runCatching { c.threadOutput("th1", "t1", ".muxa/TASK.md") }.isFailure)
            assertTrue(c.thread("th2").newestOutputs.isEmpty())
            c.close()
        }
    }

    /** A message to a Task (ADR 0132) starts a paused agent again, and stays in the log. */
    @Test
    fun aMessageToATaskIsLoggedAndEndsItsPause() = runBlocking {
        withTimeout(10_000) {
            val c = V2Client.open(DemoChannel(), "test")
            val (task, _) = c.startTask("app", "One", goal = "Fix it")
            val id = c.threads(5.seconds)!!.first().id
            assertEquals(task.id, c.taskMessage("Add a test", task.id).id)
            assertEquals("Add a test", c.chatOpen(task.id).second.entries.first().text)
            c.pauseTask(task.id)
            val again = c.taskMessage("Go on", task.id)
            assertTrue(again.id != task.id && again.live)
            val record = c.thread(id)
            assertEquals(listOf(again.id), record.thread.tasks.map { it.terminal })
            assertEquals(listOf("Add a test", "Go on"), record.log.filter { it.kind == "reply" }.map { it.text })
            assertTrue(runCatching { c.taskMessage("Hello", "t99") }.isFailure)
            c.close()
        }
    }
}
