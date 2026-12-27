package tech.xdge.muxa.v2

import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable

/** What the host still needs before its first Task (ADR 0111), from `hostCheck()`. */
@Serializable
data class HostCheck(
    val checks: List<HostCheckItem>,
    /** Folders under the host's home that hold git repos, for a first Workspace. */
    @SerialName("suggested_roots") val suggestedRoots: List<SuggestedRoot> = emptyList(),
) {
    /** The checks that need the user: every one that is not `ok`. */
    val open: List<HostCheckItem> get() = checks.filter { it.state != CheckState.OK }

    /** Get started's first step: the open checks but the agents and the Workspaces, which have steps of their own. */
    val setup: List<HostCheckItem> get() = open.filter { it.id !in listOf("claude", "codex", "workspaces") }

    /** Claude Code and Codex as the check reports them, in that order. */
    val agents: List<AgentCheck>
        get() = AgentKind.entries.mapNotNull { kind -> checks.firstOrNull { it.id == kind.command }?.let { AgentCheck(kind, it) } }

    companion object {
        /** `muxa-bridge doctor --json`; null when it is not a host check (an older bridge). */
        fun decode(text: String): HostCheck? = runCatching { json.decodeFromString(serializer(), text) }.getOrNull()
    }
}

@Serializable
data class HostCheckItem(
    /** `daemon`, `hc`, `git`, `claude`, `codex`, `workspace-root:<name>`… An unknown id shows by its title. */
    val id: String,
    val state: CheckState,
    val title: String,
    val detail: String? = null,
    val fix: CheckFix? = null,
)

@Serializable
enum class CheckState {
    @SerialName("ok") OK,
    @SerialName("warn") WARN,
    @SerialName("fail") FAIL,
}

@Serializable
data class CheckFix(
    val text: String,
    /** For the user to copy and run on the host; the app never runs it. */
    val command: String? = null,
)

@Serializable
data class SuggestedRoot(
    /** As typed: `~/Projects`. */
    val path: String,
    val repos: Int,
)

/** An agent a Workspace can run (ADR 0111): its command, and the login muxa names for it as a subscription (ADR 0103). */
enum class AgentKind(val id: String, val title: String, val command: String, val home: String) {
    CLAUDE("claude-code", "Claude Code", "claude", "~/.claude"),
    CODEX("codex", "Codex", "codex", "~/.codex"),
    ;

    val other: AgentKind get() = if (this == CLAUDE) CODEX else CLAUDE

    companion object {
        /** The kind a Workspace's agent command runs: its program's name. */
        fun of(command: String?): AgentKind? {
            val program = command?.trim()?.split(" ")?.firstOrNull()?.substringAfterLast('/') ?: return null
            return entries.firstOrNull { it.command == program }
        }

        /** The kind the wire names [id]; null for one a newer host added. */
        fun ofId(id: String?): AgentKind? = entries.firstOrNull { it.id == id }
    }
}

/** One agent in Get started. */
data class AgentCheck(val kind: AgentKind, val item: HostCheckItem) {
    enum class State {
        /** Installed and a login exists. */
        READY,

        /** Installed; the user logs in once in a login terminal. */
        LOGGED_OUT,

        /** Not installed; `fix.command` installs it. */
        MISSING,
    }

    /** The host reports `ok` for a ready agent, and an install command only for a missing one (PROTOCOL-v2.md, Host check). */
    val state: State
        get() = when {
            item.state == CheckState.OK -> State.READY
            item.fix?.command == null -> State.LOGGED_OUT
            else -> State.MISSING
        }
}
