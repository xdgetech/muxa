package tech.xdge.muxa.app.next

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test
import tech.xdge.muxa.v2.BotsOnCodex
import tech.xdge.muxa.v2.AgentFallback
import tech.xdge.muxa.v2.AgentKind
import tech.xdge.muxa.v2.LibrarySkill
import tech.xdge.muxa.v2.LibraryWorkspace
import tech.xdge.muxa.v2.Settings
import tech.xdge.muxa.v2.SettingsAgent
import tech.xdge.muxa.v2.SettingsLibrary
import tech.xdge.muxa.v2.SettingsWorkspace
import tech.xdge.muxa.v2.SubscriptionSpec
import tech.xdge.muxa.v2.SubscriptionUsage
import tech.xdge.muxa.v2.Terminal
import tech.xdge.muxa.v2.UsageWindow
import tech.xdge.muxa.v2.Workspace

/** How Settings and Start Task word the Library and the Codex fallback. */
class LibraryTextTest {
    @Test
    fun aSkillSaysWhoGetsItAndHow() {
        assertEquals("Yours" to "Claude and Codex", LibraryText.scope(LibrarySkill("spec-qa")) to LibraryText.agents(LibrarySkill("spec-qa")))
        val index = LibrarySkill("notes", workspace = "app", codex = LibrarySkill.INDEX)
        assertEquals("app" to "Codex: by index", LibraryText.scope(index) to LibraryText.agents(index))
    }

    @Test
    fun memorySaysWhatAgentsRead() {
        assertEquals("2 files · 812 B · MEMORY.md 4 of 200 lines", LibraryText.memory(LibraryWorkspace("w", null, 2, 812, 4)))
        assertEquals(
            "1 file · 14 KB · MEMORY.md 212 lines: agents read the first 200",
            LibraryText.memory(LibraryWorkspace("w", null, 1, 14_200, 212)),
        )
        assertEquals("2.4 MB", LibraryText.bytes(2_500_000))
    }

    @Test
    fun syncSaysWhenAndHowFar() {
        val lib = SettingsLibrary("~/lib", exists = true, remoteSync = true)
        assertEquals("Not synced yet", LibraryText.sync(lib) { "x" })
        assertEquals("Last sync 5m ago · up to date", LibraryText.sync(lib.copy(lastSync = 1)) { "5m ago" })
        assertEquals("Last sync 5m ago · 1 to push · 2 to pull", LibraryText.sync(lib.copy(lastSync = 1, ahead = 1, behind = 2)) { "5m ago" })
    }

    @Test
    fun instructionsFitIn16KiB() {
        assertNull(LibraryText.instructionsProblem("x".repeat(SettingsLibrary.MAX_INSTRUCTIONS_BYTES)))
        assertEquals("At most 16 KiB. This is 17.0 KiB.", LibraryText.instructionsProblem("x".repeat(17 * 1024)))
    }

    @Test
    fun startTaskSaysCodexWhileClaudeIsFullUnlessChromeKeepsIt() {
        val now = 1_000L
        val s = Settings(
            "1",
            workspaces = listOf(SettingsWorkspace("w", "~/w", agent = SettingsAgent("claude", fallback = "codex"), subscriptions = listOf("max", "chatgpt"))),
            subscriptions = listOf(SubscriptionSpec("max", "claude-code", "~/.claude"), SubscriptionSpec("chatgpt", "codex", "~/.codex")),
        )
        val usage = listOf(
            SubscriptionUsage("max", "claude-code", windows = listOf(UsageWindow(300, 96, 3_000))),
            SubscriptionUsage("chatgpt", "codex", windows = listOf(UsageWindow(300, 12, 9_000))),
        )
        val f = s.taskFallback("w", usage, chrome = false, nowSeconds = now)
        assertEquals(AgentFallback("chatgpt", 3_000, AgentKind.CODEX), f)
        assertEquals("Codex · chatgpt 12% — Claude logins full until 14:00", fallbackLine(f!!, usage, now) { "14:00" })
        assertEquals("Codex · chatgpt — Claude logins full until 14:00", fallbackLine(f, emptyList(), now) { "14:00" })
        assertNull(s.taskFallback("w", usage, chrome = true, nowSeconds = now))
    }

    @Test
    fun startOnClaudeAnywaySendsClaudeCodeOnlyForAClaudeWorkspace() {
        val claude = Workspace("w", "/w", emptyList(), agent = "claude")
        val choices = TaskChoices(title = "t").inWorkspace(claude)
        assertNull(choices.draft().agent)
        assertEquals(Terminal.CLAUDE_CODE, choices.copy(primaryOverride = Terminal.CLAUDE_CODE).draft().agent)
        // Another Workspace starts over.
        assertNull(choices.copy(primaryOverride = Terminal.CLAUDE_CODE).inWorkspace(claude).primaryOverride)
        val codex = TaskChoices(title = "t").inWorkspace(Workspace("c", "/c", emptyList(), agent = "codex"))
        assertEquals(Terminal.CODEX, codex.copy(primaryOverride = Terminal.CODEX).draft().agent)
    }

    @Test
    fun botsSayWhyTheyStayOnClaude() {
        assertEquals("Its Bots start on Codex too while Claude is full.", botsOnCodexLine(BotsOnCodex(runs = true)))
        assertEquals(
            "Its Bots stay on Claude: the Workspace has no Codex fallback.",
            botsOnCodexLine(BotsOnCodex(why = "the Workspace has no Codex fallback")),
        )
    }
}
