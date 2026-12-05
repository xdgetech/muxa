package tech.xdge.muxa.app.next

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.SegmentedButton
import androidx.compose.material3.SegmentedButtonDefaults
import androidx.compose.material3.SingleChoiceSegmentedButtonRow
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import tech.xdge.muxa.app.ui.Corners
import tech.xdge.muxa.app.ui.Icons
import tech.xdge.muxa.app.ui.LinkButton
import tech.xdge.muxa.app.ui.Palette
import tech.xdge.muxa.app.ui.PrimaryButton
import tech.xdge.muxa.app.ui.Theme
import tech.xdge.muxa.v2.AgentKind
import tech.xdge.muxa.v2.LoopChecks
import tech.xdge.muxa.v2.Patch
import tech.xdge.muxa.v2.SettingsOp
import tech.xdge.muxa.v2.SettingsWorkspace
import tech.xdge.muxa.v2.SubscriptionUsage

/** A Workspace's folders, agent command, Task Loop checks and Routines gate. Each saves on its own. */
@Composable
fun WorkspaceGeneral(editor: SettingsEditor, ws: SettingsWorkspace, plans: List<SubscriptionUsage>) {
    val save = rememberInlineSave(editor)
    val on = !editor.readOnly
    SettingsHeader("Folders")
    SettingsCard {
        Column(Modifier.padding(14.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            SavedField(ws.root, "Root folder", "settings.root", on) { save.run(listOf(SettingsOp.WorkspaceUpdate(ws.name, root = it.trim()))) }
            Lines(ws.repos, "Repos", "settings.repo", on, "app") { save.run(listOf(SettingsOp.WorkspaceUpdate(ws.name, repos = it))) }
            SavedField(ws.parkAfter.orEmpty(), "Park idle Tasks after", "settings.park", on, "Never: 30m, 12h or 2d") {
                val patch = it.trim().ifEmpty { null }?.let { p -> Patch.Set(p) } ?: Patch.Clear
                save.run(listOf(SettingsOp.WorkspaceUpdate(ws.name, parkAfter = patch)))
            }
        }
    }
    SettingsHeader("Agent")
    SettingsCard {
        AgentPicker(ws, on) { command ->
            val target = (command as? Patch.Set)?.value?.let { AgentKind.of(it)?.other }
            val hasLogin = editor.settings?.subscriptions.orEmpty().any { it.agent == target?.id && it.name in ws.subscriptions }
            val fallback = when {
                ws.agent.fallback == null -> Patch.Keep
                target != null && hasLogin -> Patch.Set(target.id)
                else -> Patch.Clear
            }
            val resetCommand = if (fallback == Patch.Keep) Patch.Keep else Patch.Clear
            save.run(listOf(SettingsOp.WorkspaceUpdate(ws.name, agentCommand = command, fallback = fallback, fallbackCommand = resetCommand)))
        }
    }
    WorkspaceLogins(editor, ws, plans) { save.run(it) }
    WorkspaceFallback(editor, ws) { save.run(it) }
    WorkspaceLibrary(editor, ws) { save.run(it) }
    SettingsHeader("Task Loop checks")
    SettingsCard { LoopChecksEditor(ws, on) { save.run(listOf(SettingsOp.SetLoopChecks(ws.name, it))) } }
    SettingsHeader("Routines")
    SettingsCard {
        Column(Modifier.padding(horizontal = 14.dp, vertical = 6.dp)) {
            SwitchField("Routines allowed", "settings.routines.gate", ws.routinesEnabled, on) {
                save.run(listOf(SettingsOp.RoutinesGate(ws.name, it, ws.directWrites)))
            }
        }
    }
    save.Error()
}

/** Claude Code, Codex or a command typed in (ADR 0111). Claude Code and Codex save at once; Custom waits for its command. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun AgentPicker(ws: SettingsWorkspace, on: Boolean, save: (Patch<String>) -> Unit) {
    val command = ws.agent.command
    // Unset runs the host's default, usually Claude Code.
    var custom by remember(command) { mutableStateOf(command != null && AgentKind.of(command) == null) }
    val picked = if (custom) null else AgentKind.of(command) ?: AgentKind.CLAUDE
    Column(Modifier.padding(14.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
        SingleChoiceSegmentedButtonRow(Modifier.fillMaxWidth()) {
            val count = AgentKind.entries.size + 1
            AgentKind.entries.forEachIndexed { i, kind ->
                SegmentedButton(
                    picked == kind,
                    {
                        custom = false
                        if (command != kind.command) save(Patch.Set(kind.command))
                    },
                    SegmentedButtonDefaults.itemShape(i, count, Corners.button),
                    Modifier.testTag("settings.agent.${kind.command}"),
                    enabled = on,
                ) { Text(kind.title) }
            }
            SegmentedButton(custom, { custom = true }, SegmentedButtonDefaults.itemShape(count - 1, count, Corners.button),
                Modifier.testTag("settings.agent.custom"), enabled = on) { Text("Custom") }
        }
        if (custom) {
            SavedField(command.orEmpty(), "Command", "settings.agent", on, "e.g. aider") {
                save(it.trim().ifEmpty { null }?.let { c -> Patch.Set(c) } ?: Patch.Clear)
            }
        }
        Text(
            if (command == null) "Not set: the host's default command, usually Claude Code." else "Its Tasks run $command.",
            color = Palette.textSecondary, style = MaterialTheme.typography.bodySmall,
            modifier = Modifier.testTag("settings.agent.note"),
        )
    }
}

/**
 * The subscriptions its agents use, in order (ADR 0103): each agent takes the first of its kind.
 * A login its env names is adopted from here.
 */
@Composable
private fun WorkspaceLogins(editor: SettingsEditor, ws: SettingsWorkspace, plans: List<SubscriptionUsage>, save: (List<SettingsOp>) -> Unit) {
    val on = !editor.readOnly
    var names by remember(ws.subscriptions) { mutableStateOf(ws.subscriptions) }
    val envLogins = editor.settings?.foundLogins.orEmpty().filter { it.workspace == ws.name }
    SettingsHeader("Subscriptions")
    SettingsCard {
        Column(Modifier.padding(14.dp).testTag("settings.subs"), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            val current = editor.settings?.currentOf(names).orEmpty()
            SubscriptionOrder(
                names, editor.settings?.subscriptionNames().orEmpty(), plans, "settings.subs", on, current,
                use = { save(listOf(SettingsOp.WorkspaceUpdate(ws.name, subscriptions = firstIn(names, it)))) },
            ) { names = it }
            val logins = editor.settings?.subscriptions.orEmpty().filter { it.name in names }
            if (logins.groupingBy { it.agent }.eachCount().values.any { it > 1 }) {
                SwitchField("Try another login for the same agent", "settings.subs.switch", ws.switchSubscriptions, on) {
                    save(listOf(SettingsOp.WorkspaceUpdate(ws.name, switchSubscriptions = it)))
                }
            }
            if (names != ws.subscriptions) {
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    PrimaryButton("Save", { save(listOf(SettingsOp.WorkspaceUpdate(ws.name, subscriptions = names))) },
                        Modifier.testTag("settings.subs.save"), enabled = on)
                    LinkButton("Undo", { names = ws.subscriptions })
                }
            }
            for (f in envLogins) {
                LinkButton("Make its env login a subscription", { save(listOf(Found.op(f))) }, Modifier.testTag("settings.subs.adopt"), enabled = on)
            }
        }
    }
    SettingsNote(
        if (envLogins.isEmpty()) switchNote(ws)
        else "Its env names a login. As a subscription, it shows its usage and the Workspace can list a second one.",
    )
}

/** A text the host keeps, with Save once it differs. */
@Composable
fun SavedField(value: String, label: String, tag: String, enabled: Boolean, placeholder: String? = null, save: (String) -> Unit) {
    var text by remember(value) { mutableStateOf(value) }
    Field(text, { text = it }, label, tag, enabled = enabled, mono = true, placeholder = placeholder)
    if (text != value) {
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            PrimaryButton("Save", { save(text) }, Modifier.testTag("$tag.save"), enabled = enabled)
            LinkButton("Undo", { text = value })
        }
    }
}

/** A list of lines, each removable, and a field to add one. [problem] says why a line cannot be added, or null. */
@Composable
fun Lines(
    values: List<String>,
    label: String,
    tag: String,
    enabled: Boolean,
    placeholder: String,
    problem: (String) -> String? = { null },
    save: (List<String>) -> Unit,
) {
    var adding by remember(values) { mutableStateOf("") }
    val why = adding.trim().takeIf { it.isNotEmpty() }?.let(problem)
    Text(label, fontSize = 13.sp)
    for (v in values) {
        Row(Modifier.fillMaxWidth().testTag("$tag.$v"), verticalAlignment = Alignment.CenterVertically) {
            Text(v, Modifier.weight(1f), fontFamily = FontFamily.Monospace, fontSize = 14.sp)
            IconButton({ save(values - v) }, Modifier.testTag("$tag.$v.remove"), enabled = enabled) { Icon(Icons.close, "Remove $v") }
        }
    }
    Row(verticalAlignment = Alignment.CenterVertically) {
        Column(Modifier.weight(1f)) { Field(adding, { adding = it }, "Add", "$tag.new", enabled, mono = true, placeholder = placeholder) }
        IconButton(
            { save(values + adding.trim()) }, Modifier.testTag("$tag.add"),
            enabled = enabled && adding.isNotBlank() && adding.trim() !in values && why == null,
        ) {
            Icon(Icons.add, "Add")
        }
    }
    why?.let { Text(it, Modifier.testTag("$tag.problem"), color = Theme.failure, fontSize = 13.sp) }
}

private enum class LoopMode { OFF, ANY, LIST }

/** Off: no Task Loops. Any: any check. List: only these checks. */
@Composable
private fun LoopChecksEditor(ws: SettingsWorkspace, enabled: Boolean, save: (LoopChecks?) -> Unit) {
    val checks = ws.loop?.checks
    val saved = when (checks) {
        null -> LoopMode.OFF
        LoopChecks.Any -> LoopMode.ANY
        is LoopChecks.List -> LoopMode.LIST
    }
    // List shows its field before the first check is saved.
    var mode by remember(saved) { mutableStateOf(saved) }
    Column(Modifier.padding(14.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
        Choice(LoopMode.entries, listOf("Off", "Any check", "Only these"), mode, "settings.loop", enabled) {
            mode = it
            when (it) {
                LoopMode.OFF -> if (saved != LoopMode.OFF) save(null)
                LoopMode.ANY -> if (saved != LoopMode.ANY) save(LoopChecks.Any)
                LoopMode.LIST -> {}
            }
        }
        if (mode == LoopMode.LIST) {
            val list = (checks as? LoopChecks.List)?.commands.orEmpty()
            Lines(list, "Checks", "settings.check", enabled, "make test") { save(if (it.isEmpty()) null else LoopChecks.List(it)) }
        }
    }
}
