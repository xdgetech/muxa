package tech.xdge.muxa.app.next

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import tech.xdge.muxa.app.ui.Icons
import tech.xdge.muxa.app.ui.KindPalette
import tech.xdge.muxa.app.ui.Palette
import tech.xdge.muxa.app.ui.SecondaryButton
import tech.xdge.muxa.v2.LibrarySkill
import tech.xdge.muxa.v2.LibraryWorkspace
import tech.xdge.muxa.v2.Patch
import tech.xdge.muxa.v2.SettingsLibrary
import tech.xdge.muxa.v2.SettingsOp

/** Settings' row that opens the Library (ADR 0112). Hidden when the host is older and has none. */
@Composable
fun LibraryRow(editor: SettingsEditor, open: () -> Unit) {
    val lib = editor.settings?.library ?: return
    SettingsHeader("Library")
    SettingsCard {
        NavRow("Library", if (lib.exists) lib.path else "Off", "settings.library", open)
    }
    SettingsNote("Instructions, skills and memory that every login and both agents share.")
}

/** Settings › Library: its folder, the git sync, the user's instructions, the skills and each Workspace's memory. */
@Composable
fun LibrarySettings(editor: SettingsEditor, lib: SettingsLibrary, back: () -> Unit) {
    val save = rememberInlineSave(editor)
    val on = !editor.readOnly
    Column(Modifier.testTag("settings.library.page")) {
        Row(Modifier.fillMaxWidth().padding(start = 4.dp, end = 14.dp, top = 4.dp), verticalAlignment = Alignment.CenterVertically) {
            IconButton(back, Modifier.testTag("library.back")) { Icon(Icons.back, "Settings") }
            Text("Library", fontSize = 20.sp, fontWeight = FontWeight.SemiBold)
        }
        SettingsCard {
            Column(Modifier.padding(14.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                SavedField(lib.path, "Folder", "settings.library.path", on, SettingsLibrary.DEFAULT_PATH) {
                    val path = it.trim().ifEmpty { null }?.let { p -> Patch.Set(p) } ?: Patch.Clear
                    save.run(listOf(SettingsOp.LibraryUpdate(path = path)))
                }
            }
        }
        if (!lib.exists) {
            SettingsWarning(
                "There is no folder at this path, so the Library is off. Create it to share instructions, skills and memory.",
                "settings.library.missing",
            )
            SettingsCard {
                ActionRow("Create the Library folder", "settings.library.create", on) {
                    save.run(listOf(SettingsOp.LibraryUpdate(create = true)))
                }
            }
            save.Error()
            return@Column
        }
        SettingsNote("Every login of Claude Code and Codex gets these instructions, rules, skills and memory.")
        LibrarySync(lib, on, save)
        SettingsHeader("Instructions")
        SettingsCard {
            Column(Modifier.padding(14.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                InstructionsEditor(lib.instructions, "settings.library.instructions", on, "Yours, for every Workspace and agent.") {
                    save.run(listOf(SettingsOp.LibraryInstructionsSet(null, it)))
                }
            }
        }
        LibrarySkills(lib.skills)
        LibraryMemory(lib.workspaces)
        save.Error()
    }
}

/** The git remote: whether the host syncs memory with it, how far it is, and what stopped it. */
@Composable
private fun LibrarySync(lib: SettingsLibrary, on: Boolean, save: InlineSave) {
    SettingsHeader("Sync")
    SettingsCard {
        Column(Modifier.padding(14.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            SwitchField("Sync with remote", "settings.library.remotesync", lib.remoteSync, on) {
                save.run(listOf(SettingsOp.LibraryUpdate(remoteSync = it)))
            }
            Text(
                lib.remote ?: "No git remote yet. Add one with git remote add in the Library folder.",
                Modifier.testTag("settings.library.remote"),
                fontFamily = if (lib.remote != null) FontFamily.Monospace else null, fontSize = 13.sp, color = Palette.textSecondary,
            )
            if (lib.remote != null) {
                val now = System.currentTimeMillis() / 1000
                EntryDetail(LibraryText.sync(lib) { lastUsedText(it, now) })
                SecondaryButton("Sync now", { save.run(listOf(SettingsOp.LibrarySync)) }, Modifier.testTag("settings.library.syncnow"), enabled = on)
            }
        }
    }
    lib.problems.forEachIndexed { i, p -> SettingsWarning(p, "settings.library.problem.$i") }
    SettingsInfo(
        "Use a private repository. Memory holds what agents learned about you, your work and your code.",
        "settings.library.private",
    )
    SettingsNote("With sync on, the host commits memory, pulls and pushes every 15 minutes.")
}

@Composable
private fun LibrarySkills(skills: List<LibrarySkill>) {
    SettingsHeader("Skills")
    SettingsCard(Modifier.testTag("settings.library.skills")) {
        if (skills.isEmpty()) SettingsNote("No skills yet. Put each in its own folder under skills/.", Modifier.padding(vertical = 8.dp))
        skills.forEachIndexed { i, s ->
            if (i > 0) CardDivider()
            Column(Modifier.fillMaxWidth().padding(horizontal = 14.dp, vertical = 10.dp).testTag("settings.library.skill.${s.name}")) {
                EntryTitle(s.name) { Chip(LibraryText.scope(s), KindPalette.todo) }
                if (s.description.isNotBlank()) EntryDetail(s.description)
                EntryDetail(LibraryText.agents(s))
            }
        }
    }
    SettingsNote("Claude Code loads every skill. Codex lists the linked ones; for the others, its instructions name the file.")
}

@Composable
private fun LibraryMemory(workspaces: List<LibraryWorkspace>) {
    SettingsHeader("Memory")
    SettingsCard(Modifier.testTag("settings.library.memory")) {
        if (workspaces.isEmpty()) SettingsNote("No Workspace has memory here yet.", Modifier.padding(vertical = 8.dp))
        workspaces.forEachIndexed { i, w ->
            if (i > 0) CardDivider()
            Column(Modifier.fillMaxWidth().padding(horizontal = 14.dp, vertical = 10.dp).testTag("settings.library.memory.${w.workspace}")) {
                EntryTitle(w.workspace)
                EntryDetail(LibraryText.memory(w))
            }
        }
    }
    SettingsNote("Claude's auto memory of each Workspace. Agents read the first ${SettingsLibrary.MEMORY_LINES_READ} lines of MEMORY.md.")
}
