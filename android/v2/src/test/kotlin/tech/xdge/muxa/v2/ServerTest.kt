package tech.xdge.muxa.v2

import kotlinx.coroutines.delay
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Assume.assumeTrue
import org.junit.Before
import org.junit.Test
import tech.xdge.muxa.transport.ProcessBytes
import java.io.File
import kotlin.time.Duration.Companion.seconds

/**
 * Against the real server on the fake backend: `make test-android-v2` sets
 * `muxa.v2server` to the built `fake_server` example.
 */
class ServerTest {
    private val program: String? = System.getProperty("muxa.v2server")
    private lateinit var server: Process
    private lateinit var socket: File

    @Before
    fun start() {
        assumeTrue("set MUXA_TEST_V2_SERVER", program != null)
        socket = File.createTempFile("muxa-v2-", ".sock").also { it.delete() }
        server = ProcessBuilder(program, socket.path).redirectOutput(ProcessBuilder.Redirect.DISCARD).start()
        repeat(100) { if (!socket.exists()) Thread.sleep(50) }
    }

    @After
    fun stop() {
        if (::server.isInitialized) server.destroy()
        if (::socket.isInitialized) socket.delete()
    }

    private suspend fun connect(state: V2Client.State = V2Client.State()) =
        V2Client.open(ProcessBytes("nc -U ${socket.path}"), "test", state)

    private suspend fun V2Client.next(skip: (V2Event) -> Boolean = { false }): V2Event {
        while (true) {
            val e = events.receive()
            if (!skip(e)) return e
        }
    }

    @Test
    fun theHostCheckListsWhatIsMissingAndWhereReposAre() = runBlocking {
        withTimeout(10_000) {
            val c = connect()
            assertEquals("fake", c.backend)
            val check = c.hostCheck()
            assertEquals(listOf("claude", "codex"), check.open.map { it.id })
            assertEquals(CheckFix("Install Codex.", "npm install -g @openai/codex"), check.checks.last().fix)
            assertEquals(listOf(SuggestedRoot("~/Projects", 12)), check.suggestedRoots)
            c.close()
        }
    }

    @Test
    fun welcomeNamesTheHost() = runBlocking {
        withTimeout(10_000) {
            val c = connect()
            assertEquals(HostInfo("fa4e0000000000000000000000000001", "fake"), c.host)
            c.close()
        }
    }

    @Test
    fun aHostWithoutHerdrCoreGreetsAndAnswersOnlyTheHostCheck() = runBlocking {
        val bare = File.createTempFile("muxa-v2-bare-", ".sock").also { it.delete() }
        val process = ProcessBuilder(program, bare.path, "--no-backend")
            .redirectOutput(ProcessBuilder.Redirect.DISCARD).start()
        try {
            repeat(100) { if (!bare.exists()) Thread.sleep(50) }
            withTimeout(10_000) {
                val c = V2Client.open(ProcessBytes("nc -U ${bare.path}"), "test")
                assertEquals(null, c.backend)
                assertTrue(c.hostCheck().checks.isNotEmpty())
                try {
                    c.terminals()
                    fail("terminals answered without herdr-core")
                } catch (e: V2Error.Refused) {
                    assertEquals("backend", e.code)
                }
                c.close()
            }
        } finally {
            process.destroy()
            bare.delete()
        }
    }

    @Test
    fun attachShowsTheScreenAndTypes() = runBlocking {
        withTimeout(10_000) {
            val c = connect()
            val demo = c.terminals().first { it.name == "demo" }
            val ch = c.attach(demo.id, 80, 24)
            assertEquals(V2Event.Paint(ch), c.next())
            assertEquals(V2Event.Output(ch, "hello ".toByteArray()), c.next())
            c.input(ch, "x".toByteArray())
            assertEquals(V2Event.Output(ch, "echo:x".toByteArray()), c.next())
            c.close()
        }
    }

    @Test
    fun theReaderListsAndOpensTheFoldersFiles() = runBlocking {
        withTimeout(10_000) {
            val c = connect()
            val demo = c.terminals().first { it.name == "demo" }
            val changes = c.readerList(demo.id, ReaderKind.CHANGES)
            assertEquals("demo", changes.root)
            assertEquals(listOf(ReaderEntry("a.txt", status = "modified", added = 1, removed = 1)), changes.entries)
            assertEquals("@@ -1 +1 @@\n-one\n+two\n", c.readerOpen(demo.id, ReaderKind.CHANGES, "a.txt").second.text)
            val image = c.readerOpen(demo.id, ReaderKind.IMAGES, "shot.png").second
            assertEquals(listOf(0x89.toByte(), 0x50, 0x4E, 0x47), image.bytes?.toList())
            try {
                c.readerOpen(demo.id, ReaderKind.DOCS, "../secret.md")
                fail("only listed files open")
            } catch (e: V2Error.Refused) {
                assertEquals("bad-request", e.code)
            }
            val zip = c.readerFolder(demo.id, "")
            assertEquals(listOf<Byte>(0x50, 0x4B, 0x05, 0x06), zip.take(4))
            try {
                c.readerFolder(demo.id, "docs")
                fail("a folder with no listed files has no zip")
            } catch (e: V2Error.Refused) {
                assertEquals("bad-request", e.code)
            }
            c.close()
        }
    }

    @Test
    fun aTasksLoopStartsAndStops() = runBlocking {
        withTimeout(10_000) {
            val c = connect()
            val (agent, _) = c.startTask("w", "fix", loop = LoopSpec(check = "make test"))
            val started = c.loopStart(agent.id, reset = true)
            assertEquals(LoopInfo(agent.id, "make test", 3, 600, "armed", 0, 1, 1), started)
            assertEquals("user", c.loopStop(agent.id).reason)
            try {
                c.startTask("w", "bad", loop = LoopSpec(check = "rm -rf /"))
                fail("only an allowed check")
            } catch (e: V2Error.Refused) {
                assertEquals("bad-request", e.code)
            }
            c.close()
        }
    }

    @Test
    fun aTasksChatOpensWithItsPrompt() = runBlocking {
        withTimeout(10_000) {
            val c = connect()
            val (agent, _) = c.startTask("w", "chat")
            val (chat, update, images) = c.chatOpen(agent.id)
            assertEquals(true, images)
            assertEquals("PNG", c.chatImage(chat, "shot.png").bytes!!.decodeToString(1, 4))
            assertEquals(listOf("Clean the build folder", "Removing it."), update.entries.map { it.text })
            assertEquals(listOf(ChatOption("Allow", "1"), ChatOption("Deny", "\u001b", cancel = true)), update.prompt?.options)
            c.chatClose(chat)
            c.close()
        }
    }

    @Test
    fun aResumeContinuesWithoutAPaint() = runBlocking {
        withTimeout(10_000) {
            val first = connect()
            val demo = first.terminals().first { it.name == "demo" }
            val ch = first.attach(demo.id, 80, 24)
            first.next()
            first.next()
            val state = first.state()
            first.close()
            delay(200)
            val again = connect(state)
            assertEquals(listOf(ch), again.resumed)
            again.input(ch, "y".toByteArray())
            // No paint and no `hello ` again: only the new output.
            assertEquals(V2Event.Output(ch, "echo:y".toByteArray()), again.next())
            again.close()
        }
    }

    @Test
    fun aCaptureReachesAWatchingDevice() = runBlocking {
        withTimeout(10_000) {
            val phone = connect()
            phone.watch()
            val mac = connect()
            val capture = mac.parseCapture("reply to the bank #personal due 12/1", "2026-11-25")
            assertEquals(Capture(ItemKind.REPLY, "to the bank", "Personal", "2026-12-01"), capture)
            val inbox = mac.inbox(V2Request.InboxAdd(capture))
            assertEquals(listOf("to the bank"), inbox.items.map { it.title })
            val pushed = phone.next { it !is V2Event.InboxChanged }
            assertEquals(V2Event.InboxChanged(inbox), pushed)
            val second = mac.inbox(V2Request.InboxAdd(Capture(ItemKind.TODO, "milk")))
            val later = mac.inbox(V2Request.InboxLater(second.items[0].id))
            assertEquals(listOf("to the bank", "milk"), later.items.map { it.title })
            try {
                mac.inbox(V2Request.InboxDone("nope"))
                fail("done on a missing item")
            } catch (e: V2Error.Refused) {
                assertEquals("not-found", e.code)
            }
            assertTrue(phone.resumed.isEmpty())
            phone.close()
            mac.close()
        }
    }

    /** The server's only Workspace is the place, so the message is sent at once (ADR 0128). */
    @Test
    fun aMessageWithoutAPlaceIsSentAndReachesAWatchingDevice() = runBlocking {
        withTimeout(10_000) {
            val phone = connect()
            phone.watch()
            val mac = connect()
            val filing = mac.fileMessage("Fix the login")
            assertEquals("sent" to FilingPlace("Personal"), filing.state to filing.place)
            val pushed = phone.next { it !is V2Event.FilingsChanged || it.filings.none(Filing::isSent) } as V2Event.FilingsChanged
            assertEquals(listOf(filing), pushed.filings)
            mac.dropFiling(filing.id)
            assertEquals(emptyList<Filing>(), mac.filings(5.seconds))
            phone.close()
            mac.close()
        }
    }

    /** The host says where each message to a Bot stands (ADR 0141). */
    @Test
    fun aMessageMarksItsProject() = runBlocking {
        withTimeout(10_000) {
            val c = connect()
            c.workspaceMessage("What is left?", "Personal", project = "Shop")
            val working = listOf(BotTalk("Shop", state = "working"))
            assertEquals(working, c.workspaceBots(5.seconds)!!.first().talks)
            // Only an answer can be read.
            c.workspaceRead("Personal", project = "Shop")
            assertEquals(working, c.workspaceBots(5.seconds)!!.first().talks)
            c.close()
        }
    }

    /** An image goes to the Bot, also without a text and before its place is known (ADR 0134). */
    @Test
    fun anImageGoesToTheBot() = runBlocking {
        withTimeout(10_000) {
            val c = connect()
            assertEquals(BotTakes.FILES, c.workspaceBotList(5.seconds)!!.second)
            val image = c.messageImage(byteArrayOf(1), "login.png")
            assertTrue(c.workspaceMessage("", "Personal", images = listOf(image)).isWorkspaceBot)
            val sent = c.fileMessage("Tidy the shop", listOf(image))
            assertEquals(true to listOf(image), sent.isSent to sent.images)
            assertTrue(runCatching { c.workspaceMessage("x", "Personal", images = listOf("gone.png")) }.isFailure)
            c.close()
        }
    }

    @Test
    fun protectSetsAndClearsTheItemsMarkAndDeleteCategoryKeepsNewItems() = runBlocking {
        withTimeout(10_000) {
            val mac = connect()
            val fresh = mac.inbox(V2Request.InboxAdd(Capture(ItemKind.TODO, "keep"))).items.first { it.title == "keep" }
            assertTrue(mac.inbox(V2Request.InboxProtect(fresh.id)).items.first { it.id == fresh.id }.protected != null)
            assertTrue(mac.inbox(V2Request.InboxUnprotect(fresh.id)).items.first { it.id == fresh.id }.protected == null)
            assertTrue(mac.inbox(V2Request.InboxDeleteCategory(1, "")).items.any { it.id == fresh.id })
            mac.close()
        }
    }

    @Test
    fun deleteOlderKeepsANewItemAndRefusesDaysOutOfRange() = runBlocking {
        withTimeout(10_000) {
            val mac = connect()
            mac.inbox(V2Request.InboxAdd(Capture(ItemKind.TODO, "fresh")))
            assertTrue(mac.inbox(V2Request.InboxDeleteOlder(1)).items.any { it.title == "fresh" })
            for (days in listOf(0, 3651)) {
                try {
                    mac.inbox(V2Request.InboxDeleteOlder(days))
                    fail("$days days")
                } catch (e: V2Error.Refused) {
                    assertEquals("bad-request", e.code)
                }
            }
            mac.close()
        }
    }

    @Test
    fun theHostReportsATaskGroupAndAWatchSendsAReport() = runBlocking {
        withTimeout(10_000) {
            val c = connect()
            val (agent, _) = c.startTask("w", "resources")
            val report = c.host()
            assertEquals(listOf("memory"), report.alerts)
            assertEquals("warn", report.memory.pressure)
            assertEquals("system", report.systemDisk?.name)
            val task = report.groups.single { it.terminal == agent.id }
            assertEquals(UsageKind.TASK, task.usageKind)
            assertTrue(report.groups.any { it.usageKind == UsageKind.SIMULATOR })
            c.hostWatch()
            val e = c.next { it !is V2Event.Host }
            assertEquals(report.groups, (e as V2Event.Host).report.groups)
            c.hostUnwatch()
            c.close()
        }
    }

    @Test
    fun diskAsksTheHostAndForceNeedsPaths() = runBlocking {
        withTimeout(10_000) {
            val c = connect()
            assertEquals(emptyList<DiskRow>(), c.disk())
            try {
                c.diskClean(force = true)
                fail("force without paths was accepted")
            } catch (e: V2Error.Refused) {
                assertEquals("bad-request", e.code)
            }
            c.close()
        }
    }

    /** ADR 0137, on the wire: the pick and the Thread that keeps it. */
    @Test
    fun aThreadKeepsTheAgentItBeganWith() = runBlocking {
        withTimeout(10_000) {
            val c = connect()
            val (one, _) = c.startTask("Personal", "One", agent = Terminal.CODEX)
            assertEquals(Terminal.CODEX, one.agent)
            val thread = c.threads(5.seconds)!!.first()
            assertEquals(Terminal.CODEX, thread.agent)
            val (two, _) = c.startTask("Personal", "Two", thread = thread.id)
            assertEquals(Terminal.CODEX, two.agent)
            c.close()
        }
    }

    @Test
    fun workspacesListTheHostsWorkspace() = runBlocking {
        withTimeout(10_000) {
            val c = connect()
            val expected = Workspace(
                "Personal", "/work", listOf("app", "docs"), agent = "claude",
                loop = WorkspaceLoop(LoopChecks.List(listOf("make test"))),
                connections = listOf(
                    WorkspaceConnection("github", isDefault = true, usedBy = UsedBy(routines = listOf("digest")), lastUsed = 1_700_000_000),
                ),
                mcp = listOf(WorkspaceMcp("docs", isDefault = true)),
                branches = mapOf("app" to "main"),
                projects = listOf(ProjectSpec("Shop", "The web shop", listOf("app"))),
                agents = listOf(WorkspaceAgent(Terminal.CLAUDE_CODE), WorkspaceAgent(Terminal.CODEX)),
            )
            assertEquals(listOf(expected), c.workspaces())
            // Every Task agent uses every connection and server of its Workspace (ADR 0075).
            val (agent, _) = c.startTask("Personal", "uses")
            val after = c.workspaces().single()
            assertTrue(agent.id in after.connections[0].usedBy.tasks)
            assertTrue(agent.id in after.mcp[0].usedBy.tasks)
            c.close()
        }
    }

    @Test
    fun aReviewIsApprovedOrSentBackToItsAgent() = runBlocking {
        withTimeout(10_000) {
            val c = connect()
            val (agent, _) = c.startTask("w", "close")
            val review = c.inbox(V2Request.TaskReview(agent.id)).items.first { it.terminal == agent.id }
            assertEquals(ItemKind.REVIEW, review.kind)
            val approved = c.inbox(V2Request.InboxApprove(review.id))
            assertTrue(approved.done.any { it.id == review.id })
            assertTrue(c.terminals().none { it.id == agent.id })

            val (other, _) = c.startTask("w", "again")
            val second = c.inbox(V2Request.TaskReview(other.id)).items.first { it.terminal == other.id }
            val sent = c.inbox(V2Request.InboxRequestChanges(second.id, "Add a test."))
            assertTrue(sent.done.any { it.id == second.id })
            assertTrue(sent.items.none { it.id == second.id })
            c.close()
        }
    }

    @Test
    fun aPausedTaskKeepsItsItemAndResumes() = runBlocking {
        withTimeout(10_000) {
            val c = connect()
            c.watch()
            val (agent, _) = c.startTask("w", "pause me")
            val review = c.inbox(V2Request.TaskReview(agent.id)).items.first { it.terminal == agent.id }
            val record = c.pauseTask(agent.id)
            assertEquals(agent.id to false, record.terminal.id to record.terminal.live)
            assertEquals("pause me", record.terminal.taskTitle)
            assertTrue(c.terminals().none { it.id == agent.id })
            assertEquals(listOf(record), c.pausedTasks())
            val pushed = c.next { it !is V2Event.PausedChanged }
            assertEquals(V2Event.PausedChanged(listOf(record)), pushed)

            val (again, existing) = c.resumeTask(agent.id)
            assertEquals(false, existing)
            assertEquals("pause me", again.taskTitle)
            assertEquals(again.id, c.inbox().items.first { it.id == review.id }.terminal)
            assertTrue(c.pausedTasks().isEmpty())

            c.pauseTask(again.id)
            val closed = c.inbox(V2Request.CloseTask(again.id))
            assertTrue(closed.done.any { it.id == review.id })
            assertTrue(c.pausedTasks().isEmpty())
            c.close()
        }
    }

    @Test
    fun claudeInChromeStartsAndARestartKeepsTheItem() = runBlocking {
        withTimeout(10_000) {
            val c = connect()
            val (agent, _) = c.startTask("w", "chrome", chrome = true)
            assertEquals("on", agent.labels["muxa.chrome"])
            val review = c.inbox(V2Request.TaskReview(agent.id)).items.first { it.terminal == agent.id }

            val (off, existing) = c.restartTask(agent.id, chrome = false)
            assertEquals(false, existing)
            assertEquals(null to "chrome", off.labels["muxa.chrome"] to off.taskTitle)
            assertEquals(off.id, c.inbox().items.first { it.id == review.id }.terminal)
            val (on, _) = c.restartTask(off.id, chrome = true)
            assertEquals(true, on.chrome)
            assertTrue(c.pausedTasks().isEmpty())
            c.close()
        }
    }

    @Test
    fun routinesListAndRunOnce() = runBlocking {
        withTimeout(10_000) {
            val c = connect()
            val (routines, problems, off) = c.routines()
            assertEquals(listOf("digest", "audit"), routines.map { it.name })
            assertEquals("09:00", routines[0].at)
            assertEquals(1_700_003_600L, routines[0].waitingUntil)
            assertEquals(null, routines[1].waitingUntil)
            assertTrue(problems.isEmpty())
            assertEquals(listOf(RoutinesOff("lab", 2)), off)
            c.runRoutine("Personal", "audit")
            try {
                c.runRoutine("Personal", "digest")
                fail("digest already runs")
            } catch (e: V2Error.Refused) {
                assertEquals("conflict", e.code)
            }
            c.close()
        }
    }

    @Test
    fun subscriptionsComeWithTheirLimits() = runBlocking {
        withTimeout(10_000) {
            val c = connect()
            assertEquals(
                listOf(
                    SubscriptionUsage(
                        "claude-work", "claude-code", "Max 20x",
                        listOf(UsageWindow(300, 82, 1_764_014_400), UsageWindow(10_080, 31, 1_764_320_400)),
                        1_764_000_120,
                    ),
                ),
                c.subscriptions(),
            )
            c.close()
        }
    }

    @Test
    fun tokenUsageComesByWorkspaceAndTask() = runBlocking {
        withTimeout(10_000) {
            val c = connect()
            assertEquals(
                TokenUsage(
                    "2026-11-24",
                    listOf(WorkspaceTokens("Personal", 1_200_000, 9_000_000, 84_000)),
                    listOf(TaskTokens("Personal", "/work/demo", "demo", 800_000, 6_000_000, 60_000)),
                ),
                c.tokenUsage("2026-11-24"),
            )
            c.close()
        }
    }

    @Test
    fun settingsShowTheFilesAndApplyOpsOnce() = runBlocking {
        withTimeout(10_000) {
            val c = connect()
            val expected = Settings(
                "1", readOnly = false, problem = null,
                workspaces = listOf(
                    SettingsWorkspace(
                        "Personal", "~/personal", listOf("~/src/app"),
                        foundRepos = listOf("app", "docs"), hiddenRepos = listOf("docs"), parkAfter = null,
                        agent = SettingsAgent("claude", listOf(EnvKey("CLAUDE_CONFIG_DIR", true))),
                        loop = WorkspaceLoop(LoopChecks.List(listOf("make test"))),
                        routinesEnabled = true, directWrites = false,
                        connections = listOf(SettingsConnection("github", "GITHUB_TOKEN", "me@example.com", "read", SecretState.SET)),
                        mcp = listOf(
                            McpSpec("docs", command = "npx", args = listOf("-y", "docs-mcp")),
                            McpSpec("web", url = "https://web.example/mcp", enabled = false),
                        ),
                        routines = listOf(
                            SettingsRoutine(
                                "digest", at = "08:00", timezone = "Europe/Berlin", instructions = "routines/digest.md",
                                enabled = true, instructionsText = "Summarize the day.\n",
                            ),
                        ),
                        projects = listOf(ProjectSpec("Shop", "The web shop", listOf("app"))),
                    ),
                ),
                workers = listOf(WorkerSpec("reviewer", "Reviews diffs", "claude-code")),
                subscriptions = listOf(SubscriptionSpec("claude-work", "claude-code", "~/.claude-work", plan = "Max 20x")),
                foundLogins = listOf(FoundLogin("claude-code", workspace = "Personal")),
                build = SettingsBuild(dir = "/ssd/build", dropAfter = null, dirFound = true),
                library = SettingsLibrary(
                    SettingsLibrary.DEFAULT_PATH, exists = true, instructions = "Answer briefly.\n",
                    skills = listOf(LibrarySkill("spec-qa", "Check acceptance criteria in the running app")),
                    workspaces = listOf(LibraryWorkspace("Personal", "", memoryFiles = 2, memoryBytes = 812, memoryLines = 4)),
                ),
            )
            assertEquals(expected, c.settings())
            val ops = listOf(
                SettingsOp.EnvSet("Personal", "FOO", "bar"),
                SettingsOp.ConnectionAdd("Personal", ConnectionSpec("linear", "LINEAR_API_KEY"), "s3cret"),
            )
            val after = c.settingsUpdate("1", ops)
            assertEquals("2", after.revision)
            val ws = after.workspaces.single()
            assertEquals(listOf("CLAUDE_CONFIG_DIR", "FOO"), ws.agent.env.map { it.key })
            assertEquals(SecretState.SET, ws.connections.single { it.name == "linear" }.secret)
            val build = c.settingsUpdate(
                after.revision,
                listOf(
                    SettingsOp.BuildUpdate(dir = Patch.Clear, dropAfter = Patch.Set("12h")),
                    SettingsOp.BuildUpdate(extraPaths = listOf("out")),
                ),
            )
            assertEquals(SettingsBuild(dir = null, dropAfter = "12h", dirFound = false, extraPaths = listOf("out")), build.build)
            val library = c.settingsUpdate(
                build.revision,
                listOf(
                    SettingsOp.LibraryInstructionsSet("Personal", "Plan in May.\n"),
                    SettingsOp.WorkspaceUpdate("Personal", fallback = Patch.Set("codex"), sharedMemory = false),
                    SettingsOp.LibrarySync,
                ),
            )
            assertEquals("Plan in May.\n", library.library?.workspace("Personal")?.instructions)
            val personal = library.workspaces.single()
            assertEquals(SettingsAgent.FALLBACK_CODEX to false, personal.agent.fallback to personal.sharedMemory)
            val text = json.encodeToString(Settings.serializer(), after)
            assertTrue(text, "s3cret" !in text && "bar" !in text)
            try {
                c.settingsUpdate("1", ops)
                fail("a stale revision")
            } catch (e: V2Error.Refused) {
                assertEquals("conflict", e.code)
            }
            c.close()
        }
    }
}
