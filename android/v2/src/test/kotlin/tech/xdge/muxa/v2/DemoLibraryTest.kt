package tech.xdge.muxa.v2

import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import kotlin.time.Duration.Companion.seconds

/** The demo server's Library (ADR 0112) and its Codex fallback (ADR 0113, ADR 0114). */
class DemoLibraryTest {
    private suspend fun open(content: DemoContent = DemoContent.STANDARD) = V2Client.open(DemoChannel(content), "test")

    private suspend fun refusal(block: suspend () -> Unit): V2Error.Refused {
        try {
            block()
        } catch (e: V2Error.Refused) {
            return e
        }
        throw AssertionError("not refused")
    }

    @Test
    fun theDemoHasALibraryAndAWorkspaceThatFallsBack() = runBlocking {
        withTimeout(10_000) {
            val c = open()
            val s = c.settings()
            val lib = s.library!!
            assertEquals(Triple(SettingsLibrary.DEFAULT_PATH, true, true), Triple(lib.path, lib.exists, lib.remoteSync))
            assertEquals(listOf("spec-qa", "release-notes"), lib.skills.map { it.name })
            assertEquals(812L, lib.workspace("Personal")?.memoryBytes)
            val personal = s.workspaces.first { it.name == "Personal" }
            assertEquals(SettingsAgent.FALLBACK_CODEX, personal.agent.fallback)
            assertEquals(true, personal.botsOnCodex?.runs)
            assertEquals(false, s.workspaces.first { it.name == "app" }.botsOnCodex?.runs)
            c.close()
        }
    }

    @Test
    fun libraryOpsChangeTheView() = runBlocking {
        withTimeout(10_000) {
            val c = open()
            val s = c.settingsUpdate(
                "1",
                listOf(
                    SettingsOp.LibraryUpdate(path = Patch.Set("~/lib"), remoteSync = false),
                    SettingsOp.LibraryInstructionsSet(null, "Be brief.\n"),
                    SettingsOp.LibraryInstructionsSet("Personal", "Plan in May.\n"),
                    SettingsOp.LibraryInstructionsSet("new", "Hi.\n"),
                    SettingsOp.LibraryImport("chatgpt"),
                    SettingsOp.LibrarySync,
                ),
            )
            val lib = s.library!!
            assertEquals(Triple("~/lib", false, "Be brief.\n"), Triple(lib.path, lib.remoteSync, lib.instructions))
            assertEquals("Plan in May.\n", lib.workspace("Personal")?.instructions)
            assertEquals("Hi.\n", lib.workspace("new")?.instructions)
            assertEquals(0, lib.ahead)
            val back = c.settingsUpdate(s.revision, listOf(SettingsOp.LibraryUpdate(path = Patch.Clear)))
            assertEquals(SettingsLibrary.DEFAULT_PATH, back.library?.path)
            assertEquals("bad-request", refusal { c.settingsUpdate(back.revision, listOf(SettingsOp.LibraryImport("nope"))) }.code)
            val big = "x".repeat(SettingsLibrary.MAX_INSTRUCTIONS_BYTES + 1)
            assertEquals("bad-request", refusal { c.settingsUpdate(back.revision, listOf(SettingsOp.LibraryInstructionsSet(null, big))) }.code)
            c.close()
        }
    }

    @Test
    fun instructionsNeedTheFolderOrItsCreateInTheSameUpdate() = runBlocking {
        withTimeout(10_000) {
            val c = open(DemoContent.STANDARD.copy(settings = Settings("1", library = SettingsLibrary(SettingsLibrary.DEFAULT_PATH))))
            val text = SettingsOp.LibraryInstructionsSet(null, "Hi.\n")
            assertEquals("bad-request", refusal { c.settingsUpdate("1", listOf(text)) }.code)
            val s = c.settingsUpdate("1", listOf(SettingsOp.LibraryUpdate(create = true), text))
            assertEquals(true to "Hi.\n", s.library?.exists to s.library?.instructions)
            c.close()
        }
    }

    @Test
    fun aWorkspacesFallbackIsSavedWhenItHasATargetLogin() = runBlocking {
        withTimeout(10_000) {
            val c = open()
            val on = SettingsOp.WorkspaceUpdate(
                "app", fallback = Patch.Set("codex"), fallbackCommand = Patch.Set("codex --profile work"), library = Patch.Set("work"),
                sharedMemory = false,
            )
            assertEquals("bad-request", refusal { c.settingsUpdate("1", listOf(on)) }.code)
            val s = c.settingsUpdate("1", listOf(on.copy(workspace = "Personal")))
            val personal = s.workspaces.first { it.name == "Personal" }
            assertEquals(SettingsAgent("claude", fallback = "codex", fallbackCommand = "codex --profile work"), personal.agent)
            assertEquals(Triple("work", false, true), Triple(personal.library, personal.sharedMemory, personal.botsOnCodex?.runs))
            val off = c.settingsUpdate(s.revision, listOf(SettingsOp.WorkspaceUpdate("Personal", fallback = Patch.Clear)))
            assertEquals(false, off.workspaces.first { it.name == "Personal" }.botsOnCodex?.runs)
            val wrong = SettingsOp.WorkspaceUpdate("app", fallback = Patch.Set("aider"))
            assertEquals("bad-request", refusal { c.settingsUpdate(off.revision, listOf(wrong)) }.code)
            c.close()
        }
    }

    /** ADR 0135: the Task's agent, else its Thread's, else the Workspace's. */
    @Test
    fun aTaskStartsOnThePickedAgentAndItsThreadKeepsIt() = runBlocking {
        withTimeout(10_000) {
            val c = open(DemoContent.STANDARD)
            val (one, _) = c.startTask("Personal", "One", agent = Terminal.CODEX)
            assertEquals(Terminal.CODEX to null, one.agent to one.fallbackUntil)
            val thread = c.threads(5.seconds)!!.first()
            assertEquals(Terminal.CODEX, thread.agent)
            val (two, _) = c.startTask("Personal", "Two", thread = thread.id)
            assertEquals(Terminal.CODEX, two.agent)
            val (three, _) = c.startTask("Personal", "Three", agent = Terminal.CLAUDE_CODE, thread = thread.id)
            assertEquals(Terminal.CLAUDE_CODE, three.agent)
            assertEquals("bad-request", refusal { c.startTask("Personal", "Four", chrome = true, agent = Terminal.CODEX) }.code)
            c.close()
        }
    }

    @Test
    fun aWorkspaceSaysWhyAnAgentCannotBePicked() = runBlocking {
        withTimeout(10_000) {
            val c = open(DemoContent.SECOND)
            val app = c.workspaces().first()
            assertEquals(WorkspaceAgent(Terminal.CLAUDE_CODE), app.agents.first())
            val why = app.agents.last().why.orEmpty()
            assertTrue(why.contains("Codex is not installed"))
            assertTrue(refusal { c.startTask("app", "Bad", agent = Terminal.CODEX) }.message.orEmpty().contains(why))
            c.close()
        }
    }

    /** Personal's Claude logins are full and chatgpt has room: a new Task starts on Codex unless the user keeps it on Claude. */
    @Test
    fun aNewTaskFallsBackToCodexWhileClaudeIsFull() = runBlocking {
        withTimeout(10_000) {
            val now = System.currentTimeMillis() / 1000
            val full = listOf(
                SubscriptionUsage("claude-personal", "claude-code", windows = listOf(UsageWindow(300, 97, now + 3_600))),
                SubscriptionUsage("claude-spare", "claude-code", windows = listOf(UsageWindow(300, 100, now + 1_800))),
                SubscriptionUsage("chatgpt", "codex", windows = listOf(UsageWindow(300, 12, now + 7_200))),
            )
            val c = open(DemoContent.STANDARD.copy(subscriptions = full))
            val (codex, _) = c.startTask("Personal", "Trip")
            assertEquals("codex", codex.agent)
            assertEquals(now + 1_800, codex.fallbackUntil)
            val (claude, _) = c.startTask("Personal", "Trip anyway", agent = Terminal.CLAUDE_CODE)
            assertEquals(Terminal.CLAUDE_CODE to null, claude.agent to claude.fallbackUntil)
            val (chrome, _) = c.startTask("Personal", "Trip in Chrome", chrome = true)
            assertEquals(Terminal.CLAUDE_CODE, chrome.agent)
            assertEquals("bad-request", refusal { c.startTask("Personal", "Trip", agent = "aider") }.code)
            // app has no fallback.
            val (app, _) = c.startTask("app", "Fix")
            assertEquals(Terminal.CLAUDE_CODE, app.agent)
            c.close()
        }
    }

    @Test
    fun theDemosCodexTaskShowsItsFallback() = runBlocking {
        withTimeout(10_000) {
            val c = open()
            val trip = c.terminals().first { it.taskTitle == "Plan the trip" }
            assertTrue(trip.onCodex)
            assertEquals(1_764_000_000L, trip.fallbackUntil)
            c.close()
        }
    }
}
