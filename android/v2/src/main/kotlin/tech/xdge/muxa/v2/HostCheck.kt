package tech.xdge.muxa.v2

import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable

/** What the host still needs before its first Task (ADR 0109), from `hostCheck()`. */
@Serializable
data class HostCheck(
    val checks: List<HostCheckItem>,
    /** Folders under the host's home that hold git repos, for a first Workspace. */
    @SerialName("suggested_roots") val suggestedRoots: List<SuggestedRoot> = emptyList(),
) {
    /** The checks that need the user: every one that is not `ok`. */
    val open: List<HostCheckItem> get() = checks.filter { it.state != CheckState.OK }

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
