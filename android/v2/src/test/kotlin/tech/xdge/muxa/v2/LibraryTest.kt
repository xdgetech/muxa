package tech.xdge.muxa.v2

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

/** The Library (ADR 0112), the Codex fallback (ADR 0113) and Bots on Codex (ADR 0114) on the wire. */
class LibraryTest {
    @Test
    fun aNewHostsSettingsDecode() {
        val s = json.decodeFromString(
            Settings.serializer(),
            """
            {"revision":"1","workspaces":[{"name":"w","root":"~/w",
              "agent":{"command":"claude","env":[],"fallback":"codex","fallback_command":"codex --profile x"},
              "library":"work","shared_memory":false,
              "bots_on_codex":{"runs":true,"not_applied":["WebFetch: Codex has no fetch tool"]}}],
             "library":{"path":"~/lib","exists":true,"remote_sync":true,"remote":"git@example.com:me/lib.git",
              "last_sync":1764000000,"ahead":1,"behind":2,"problems":["sync stopped"],"instructions":"Be brief.\n",
              "skills":[{"name":"spec-qa","description":"QA","codex":"linked"},{"name":"notes","workspace":"w","codex":"index"}],
              "workspaces":[{"workspace":"w","instructions":null,"memory_files":3,"memory_bytes":900,"memory_lines":210}]}}
            """,
        )
        val w = s.workspaces.single()
        assertEquals(SettingsAgent("claude", fallback = "codex", fallbackCommand = "codex --profile x"), w.agent)
        assertEquals(Triple("work", false, "work"), Triple(w.library, w.sharedMemory, w.libraryFolder))
        assertEquals(BotsOnCodex(runs = true, notApplied = listOf("WebFetch: Codex has no fetch tool")), w.botsOnCodex)
        val lib = s.library!!
        assertEquals(Triple(true, 1, 2), Triple(lib.remoteSync, lib.ahead, lib.behind))
        assertEquals(listOf(LibrarySkill.LINKED, LibrarySkill.INDEX), lib.skills.map { it.codex })
        assertEquals(LibraryWorkspace("w", null, 3, 900, 210), lib.workspace("w"))
    }

    @Test
    fun anOlderHostsSettingsDecodeWithTheDefaults() {
        val s = json.decodeFromString(Settings.serializer(), """{"revision":"1","workspaces":[{"name":"w","root":"~/w"}]}""")
        val w = s.workspaces.single()
        assertNull(s.library)
        assertEquals(Triple(true, null, null), Triple(w.sharedMemory, w.agent.fallback, w.botsOnCodex))
        assertEquals("w", w.libraryFolder)
    }

    @Test
    fun opsEncodeToTheProtocolsJson() {
        val ops = listOf(
            SettingsOp.WorkspaceUpdate("w", fallback = Patch.Set("codex"), fallbackCommand = Patch.Clear) to
                """{"op":"workspace-update","workspace":"w","fallback":"codex","fallback_command":null}""",
            SettingsOp.WorkspaceUpdate("w", library = Patch.Clear, sharedMemory = false) to
                """{"op":"workspace-update","workspace":"w","library":null,"shared_memory":false}""",
            SettingsOp.LibraryUpdate() to """{"op":"library-update"}""",
            SettingsOp.LibraryUpdate(path = Patch.Set("~/lib"), remoteSync = true, create = true) to
                """{"op":"library-update","path":"~/lib","remote_sync":true,"create":true}""",
            SettingsOp.LibraryUpdate(path = Patch.Clear) to """{"op":"library-update","path":null}""",
            SettingsOp.LibraryInstructionsSet(null, "Hi.\n") to """{"op":"library-instructions-set","text":"Hi.\n"}""",
            SettingsOp.LibraryInstructionsSet("w", "") to """{"op":"library-instructions-set","workspace":"w","text":""}""",
            SettingsOp.LibraryImport("work") to """{"op":"library-import","subscription":"work"}""",
            SettingsOp.LibrarySync to """{"op":"library-sync"}""",
        )
        for ((op, expected) in ops) {
            assertEquals(json.parseToJsonElement(expected), op.json())
            assertEquals(op, SettingsOp.fromJson(op.json()))
        }
        assertNull(SettingsOp.LibrarySync.workspaceName)
    }

    @Test
    fun startOnClaudeAnywayGoesOnTheWireOnlyWhenAsked() {
        assertNull(V2Request.StartTask("w", "Fix").json(1)["agent"])
        assertEquals("\"claude-code\"", V2Request.StartTask("w", "Fix", agent = Terminal.CLAUDE_CODE).json(2)["agent"].toString())
    }

    @Test
    fun aTerminalNamesItsAgentAndFallback() {
        val t = Terminal("t", live = true, cols = 80, rows = 24, labels = mapOf("muxa.agent" to "codex", "muxa.fallback" to "1764000000"))
        assertEquals(Triple("codex", true, 1_764_000_000L), Triple(t.agent, t.onCodex, t.fallbackUntil))
        val old = Terminal("o", live = true, cols = 80, rows = 24)
        assertEquals(Triple(null, false, null), Triple(old.agent, old.onCodex, old.fallbackUntil))
    }

    @Test
    fun aWorkspaceFallsBackOnlyWhileEveryClaudeLoginIsFullAndCodexHasRoom() {
        val now = 1_000L
        val s = Settings(
            "1",
            workspaces = listOf(
                SettingsWorkspace(
                    "w", "~/w", agent = SettingsAgent("claude", fallback = "codex"),
                    subscriptions = listOf("a", "b", "gpt"),
                ),
            ),
            subscriptions = listOf(
                SubscriptionSpec("a", "claude-code", "~/.claude"),
                SubscriptionSpec("b", "claude-code", "~/.claude-b"),
                SubscriptionSpec("gpt", "codex", "~/.codex"),
            ),
        )
        fun use(name: String, agent: String, percent: Int, resets: Long) =
            SubscriptionUsage(name, agent, windows = listOf(UsageWindow(300, percent, resets)))
        val full = listOf(use("a", "claude-code", 97, 5_000), use("b", "claude-code", 100, 3_000), use("gpt", "codex", 12, 9_000))
        assertEquals(AgentFallback("gpt", 3_000, AgentKind.CODEX), s.agentFallback("w", full, now))
        // One Claude login with room, or one with no data, keeps the Task on Claude.
        assertNull(s.agentFallback("w", full.map { if (it.name == "b") use("b", "claude-code", 60, 3_000) else it }, now))
        assertNull(s.agentFallback("w", full.filter { it.name != "b" }, now))
        // A full Codex login, or a window past its reset.
        assertNull(s.agentFallback("w", full.map { if (it.name == "gpt") use("gpt", "codex", 99, 9_000) else it }, now))
        assertNull(s.agentFallback("w", full, nowSeconds = 6_000))
        val off = s.copy(workspaces = s.workspaces.map { it.copy(agent = it.agent.copy(fallback = null)) })
        assertNull(off.agentFallback("w", full, now))

        val reversed = s.copy(workspaces = s.workspaces.map {
            it.copy(agent = SettingsAgent("codex", fallback = "claude-code"))
        })
        val codexFull = listOf(full[0], use("b", "claude-code", 20, 3_000), use("gpt", "codex", 95, 9_000))
        assertEquals(AgentFallback("b", 9_000, AgentKind.CLAUDE), reversed.agentFallback("w", codexFull, now))
        val firstOnly = reversed.copy(workspaces = reversed.workspaces.map { it.copy(switchSubscriptions = false) })
        assertNull(firstOnly.agentFallback("w", codexFull, now))
    }
}
