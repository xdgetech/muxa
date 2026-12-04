package tech.xdge.muxa.v2

import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable

/**
 * The host's Library (ADR 0112): the instructions, rules, skills and memory every login and both agents get.
 * Without the folder ([exists] false) the Library is off and the other fields are empty.
 */
@Serializable
data class SettingsLibrary(
    /** As written, `~/` included; the default when the file names none. */
    val path: String,
    val exists: Boolean = false,
    /** The daemon commits memory, pulls and pushes with the Library's git remote. */
    @SerialName("remote_sync") val remoteSync: Boolean = false,
    /** The remote's URL, credentials left out. */
    val remote: String? = null,
    /** Unix seconds of the last sync that finished. */
    @SerialName("last_sync") val lastSync: Long? = null,
    /** Commits against the upstream. */
    val ahead: Int = 0,
    val behind: Int = 0,
    /** What to fix: a stopped sync, skills in the old folder, a login skill that hides a Library skill. */
    val problems: List<String> = emptyList(),
    /** The user's `INSTRUCTIONS.md`; null when it cannot be read. */
    val instructions: String? = null,
    val skills: List<LibrarySkill> = emptyList(),
    /** Each Workspace with a part in the Library. */
    val workspaces: List<LibraryWorkspace> = emptyList(),
) {
    fun workspace(name: String): LibraryWorkspace? = workspaces.firstOrNull { it.workspace == name }

    companion object {
        /** The default `[library] path`. */
        const val DEFAULT_PATH = "~/.config/muxa/library"

        /** `library-instructions-set` takes at most this many bytes. */
        const val MAX_INSTRUCTIONS_BYTES = 16 * 1024

        /** Agents read this many lines of `MEMORY.md`. */
        const val MEMORY_LINES_READ = 200
    }
}

@Serializable
data class LibrarySkill(
    val name: String,
    val description: String = "",
    /** Null: the user's, for every Workspace. */
    val workspace: String? = null,
    /** How Codex gets it: [LINKED] (its skill list) or [INDEX] (its instructions name the file). Claude Code always loads it. */
    val codex: String = LINKED,
) {
    companion object {
        const val LINKED = "linked"
        const val INDEX = "index"
    }
}

/** A Workspace's part of the Library. */
@Serializable
data class LibraryWorkspace(
    val workspace: String,
    /** Its `INSTRUCTIONS.md`; null when it cannot be read. */
    val instructions: String? = null,
    /** Files in its memory folder. */
    @SerialName("memory_files") val memoryFiles: Int = 0,
    @SerialName("memory_bytes") val memoryBytes: Long = 0,
    /** Lines of `MEMORY.md`; agents read the first [SettingsLibrary.MEMORY_LINES_READ]. */
    @SerialName("memory_lines") val memoryLines: Int = 0,
)

/** Whether a Workspace's Bots start on Codex while Claude is full (ADR 0114). Read only. */
@Serializable
data class BotsOnCodex(
    val runs: Boolean = false,
    /** Why they stay on Claude, when [runs] is false. */
    val why: String? = null,
    /** Bot rules that have no Codex form, each with the reason. */
    @SerialName("not_applied") val notApplied: List<String> = emptyList(),
)
