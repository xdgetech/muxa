package tech.xdge.muxa.app.next

import tech.xdge.muxa.v2.LibrarySkill
import tech.xdge.muxa.v2.LibraryWorkspace
import tech.xdge.muxa.v2.SettingsLibrary
import java.util.Locale

// How Settings words the Library (ADR 0112). The host keeps the files; these only read the view.

object LibraryText {
    /** Who gets the skill: the user's for every Workspace, or one Workspace's. */
    fun scope(s: LibrarySkill): String = s.workspace ?: "Yours"

    /** How each agent gets it. Claude Code loads every skill; Codex lists a linked one, or its instructions name the file. */
    fun agents(s: LibrarySkill): String = if (s.codex == LibrarySkill.INDEX) "Codex: by index" else "Claude and Codex"

    /** `2 files · 812 B · MEMORY.md 4 of 200 lines`; past 200 lines it says what agents miss. */
    fun memory(w: LibraryWorkspace): String {
        val read = SettingsLibrary.MEMORY_LINES_READ
        val lines = if (w.memoryLines > read) "MEMORY.md ${w.memoryLines} lines: agents read the first $read"
        else "MEMORY.md ${w.memoryLines} of $read lines"
        return listOf(count(w.memoryFiles, "file"), bytes(w.memoryBytes), lines).joinToString(" · ")
    }

    /** `Last sync 14:00 · 1 to push · 2 to pull`, or `Not synced yet`. [time] formats Unix seconds. */
    fun sync(lib: SettingsLibrary, time: (Long) -> String): String {
        val last = lib.lastSync?.let { "Last sync ${time(it)}" } ?: "Not synced yet"
        val counts = listOfNotNull(
            "${lib.ahead} to push".takeIf { lib.ahead > 0 },
            "${lib.behind} to pull".takeIf { lib.behind > 0 },
        )
        return (listOf(last) + counts.ifEmpty { listOfNotNull("up to date".takeIf { lib.lastSync != null }) }).joinToString(" · ")
    }

    /** Why the instructions cannot be saved: the host takes at most 16 KiB. Null when they fit. */
    fun instructionsProblem(text: String): String? {
        val size = text.toByteArray(Charsets.UTF_8).size
        if (size <= SettingsLibrary.MAX_INSTRUCTIONS_BYTES) return null
        return "At most 16 KiB. This is ${String.format(Locale.ROOT, "%.1f", size / KIB)} KiB."
    }

    /** `812 B`, `14 KB`, `2.4 MB`. */
    fun bytes(n: Long): String = when {
        n < KIB -> "$n B"
        n < MIB -> "${Math.round(n / KIB)} KB"
        else -> String.format(Locale.ROOT, "%.1f MB", n / MIB)
    }

    private const val KIB = 1024.0
    private const val MIB = KIB * KIB
}
