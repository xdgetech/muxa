package tech.xdge.muxa.app.next

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.launch
import tech.xdge.muxa.app.ui.LinkButton
import tech.xdge.muxa.app.ui.Palette
import tech.xdge.muxa.app.ui.PrimaryButton
import tech.xdge.muxa.app.ui.SecondaryButton
import tech.xdge.muxa.app.ui.Theme
import tech.xdge.muxa.v2.AgentKind
import tech.xdge.muxa.v2.Patch
import tech.xdge.muxa.v2.SettingsOp
import tech.xdge.muxa.v2.SettingsWorkspace

// The Library (ADR 0112) and the Codex fallback (ADR 0113, ADR 0114) where other Settings pages show them.

/** An `INSTRUCTIONS.md`, null when the host could not read it, with Save once it differs. At most 16 KiB. */
@Composable
fun InstructionsEditor(text: String?, tag: String, enabled: Boolean, help: String, save: (String) -> Unit) {
    val saved = text.orEmpty()
    var draft by remember(saved) { mutableStateOf(saved) }
    val problem = LibraryText.instructionsProblem(draft)
    if (text == null) Text("INSTRUCTIONS.md could not be read. Saving replaces it.", style = MaterialTheme.typography.bodySmall)
    Field(draft, { draft = it }, "Instructions", tag, enabled, mono = true, lines = INSTRUCTION_LINES, help = help)
    problem?.let { Text(it, Modifier.testTag("$tag.problem"), color = Theme.failure, fontSize = 13.sp) }
    if (draft != saved) {
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            PrimaryButton("Save", { save(draft) }, Modifier.testTag("$tag.save"), enabled = enabled && problem == null)
            LinkButton("Undo", { draft = saved })
        }
    }
}

/**
 * What a login shares through the Library and what stays in it, and the one-time import of its memory and
 * skills. Shown in a subscription's form; nothing while the host has no Library folder.
 */
@Composable
fun LibraryShare(editor: SettingsEditor, subscription: String) {
    if (editor.settings?.library?.exists != true) return
    val scope = rememberCoroutineScope()
    var result by remember { mutableStateOf<String?>(null) }
    var failed by remember { mutableStateOf(false) }
    Text("Library", style = MaterialTheme.typography.titleSmall)
    Text("Shared from the Library: instructions, skills, memory", Modifier.testTag("sub.library.shared"), fontSize = 13.sp)
    Text(
        "Only in this login: sign-in, connectors, MCP, settings, hooks, history",
        Modifier.testTag("sub.library.own"), color = Palette.textSecondary, fontSize = 13.sp,
    )
    SecondaryButton("Bring in memory and skills", {
        scope.launch {
            val error = editor.save(listOf(SettingsOp.LibraryImport(subscription)))
            failed = error != null
            result = error ?: "Copied into the Library. The login keeps its own copy."
        }
    }, Modifier.fillMaxWidth().testTag("sub.library.import"), enabled = !editor.readOnly && !editor.saving)
    result?.let { Text(it, Modifier.testTag("sub.library.result"), color = if (failed) Theme.failure else Palette.textSecondary, fontSize = 13.sp) }
    Text(
        "Copies its memory, skills, rules and instructions in, once. Never its sign-in, settings, hooks or plugins.",
        style = MaterialTheme.typography.bodySmall,
    )
}

/** A Workspace's part of the Library: its folder there, whether memory is shared, and its own instructions. */
@Composable
fun WorkspaceLibrary(editor: SettingsEditor, ws: SettingsWorkspace, save: (List<SettingsOp>) -> Unit) {
    val lib = editor.settings?.library ?: return
    val on = !editor.readOnly
    SettingsHeader("Library")
    SettingsCard {
        Column(Modifier.padding(14.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            SavedField(ws.library.orEmpty(), "Folder in the Library", "settings.ws.library", on, ws.name) {
                val folder = it.trim().ifEmpty { null }?.let { f -> Patch.Set(f) } ?: Patch.Clear
                save(listOf(SettingsOp.WorkspaceUpdate(ws.name, library = folder)))
            }
            SwitchField("Shared memory", "settings.ws.sharedmemory", ws.sharedMemory, on) {
                save(listOf(SettingsOp.WorkspaceUpdate(ws.name, sharedMemory = it)))
            }
            if (lib.exists) {
                // No part yet is no instructions yet; a part whose file cannot be read is null.
                val part = lib.workspace(ws.libraryFolder)
                InstructionsEditor(
                    if (part == null) "" else part.instructions, "settings.ws.instructions", on, "For ${ws.name}'s agents, after yours.",
                ) { save(listOf(SettingsOp.LibraryInstructionsSet(ws.libraryFolder, it))) }
            }
        }
    }
    SettingsNote(
        when {
            !lib.exists -> "The Library folder does not exist yet. Create it under Settings › Library."
            ws.sharedMemory -> "Claude's auto memory of ${ws.name} goes to the Library, for every login."
            else -> "Each login keeps its own memory of ${ws.name}."
        },
    )
}

/** Codex while every Claude login is full (ADR 0113): the switch, the Codex command, and what the Bots do. */
@Composable
fun WorkspaceFallback(editor: SettingsEditor, ws: SettingsWorkspace, save: (List<SettingsOp>) -> Unit) {
    // An older host sends no Bots line and knows no fallback.
    val bots = ws.botsOnCodex ?: return
    val primary = if (ws.agent.command == null) AgentKind.CLAUDE else AgentKind.of(ws.agent.command) ?: return
    val target = primary.other
    val on = !editor.readOnly
    val fallback = ws.agent.fallback == target.id
    SettingsHeader("Agent fallback")
    SettingsCard {
        Column(Modifier.padding(14.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            SwitchField("Fall back to ${target.title}", "settings.ws.fallback", fallback, on) {
                val value = if (it) Patch.Set(target.id) else Patch.Clear
                save(listOf(SettingsOp.WorkspaceUpdate(ws.name, fallback = value, fallbackCommand = if (it) Patch.Keep else Patch.Clear)))
            }
            if (fallback) {
                SavedField(ws.agent.fallbackCommand.orEmpty(), "${target.title} command", "settings.ws.fallbackcommand", on, target.command) {
                    val command = it.trim().ifEmpty { null }?.let { c -> Patch.Set(c) } ?: Patch.Clear
                    save(listOf(SettingsOp.WorkspaceUpdate(ws.name, fallbackCommand = command)))
                }
            }
            if (primary == AgentKind.CODEX || fallback) {
                val label = if (primary == AgentKind.CODEX && bots.runs) "New Bot chats use Codex." else botsOnCodexLine(bots)
                Text(label, Modifier.testTag("settings.ws.botsoncodex"), color = Palette.textSecondary, fontSize = 13.sp)
                for (rule in bots.notApplied) EntryDetail("Not on Codex: $rule")
            }
        }
    }
    val hasLogin = editor.settings?.subscriptions.orEmpty().any { it.agent == target.id && it.name in ws.subscriptions }
    SettingsNote(
        if (hasLogin) "When eligible ${primary.shortName} logins reach 95%, new tasks can use ${target.title}."
        else "Add a ${target.title} subscription to this workspace to use fallback.",
    )
}

private const val INSTRUCTION_LINES = 4
