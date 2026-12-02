package tech.xdge.muxa.app.next

import android.content.ClipData
import android.content.ClipboardManager
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.RadioButton
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.launch
import tech.xdge.muxa.app.ui.LinkButton
import tech.xdge.muxa.app.ui.Palette
import tech.xdge.muxa.app.ui.PrimaryButton
import tech.xdge.muxa.app.ui.SecondaryButton
import tech.xdge.muxa.app.ui.Theme
import tech.xdge.muxa.v2.AgentCheck
import tech.xdge.muxa.v2.AgentKind
import tech.xdge.muxa.v2.CheckFix
import tech.xdge.muxa.v2.CheckState
import tech.xdge.muxa.v2.HostCheckItem
import tech.xdge.muxa.v2.Patch
import tech.xdge.muxa.v2.SettingsOp
import tech.xdge.muxa.v2.SubscriptionSpec

/**
 * Get started on the Inbox (ADR 0111): what the host still needs, the first Workspace,
 * its agent, then Start Task. Shown in place of the empty Inbox.
 */
@Composable
fun GetStartedCard(model: NextModel, nav: Nav) {
    // The card acts on its own host, which need not be the one in scope.
    val host = model.getStartedHost?.key
    val editor = remember(model, host) { SettingsEditor(model.settingsHostOf(host)) }
    val scope = rememberCoroutineScope()
    var error by remember { mutableStateOf<String?>(null) }
    // Back from a login terminal or a shell on the host: read the check again.
    LaunchedEffect(model, host) {
        editor.load()
        model.checkHostAgain()
    }
    val check = model.hostCheck
    val workspace = model.getStartedWorkspaces.firstOrNull()
    Column(
        Modifier.fillMaxWidth().border(1.dp, Palette.border, RoundedCornerShape(14.dp)).padding(16.dp).testTag("getstarted"),
        verticalArrangement = Arrangement.spacedBy(14.dp),
    ) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Text("Get started", Modifier.weight(1f), style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.SemiBold)
            LinkButton("Close", { model.getStarted = false }, Modifier.testTag("getstarted.close"), color = Palette.textSecondary)
        }
        Step(1, "Check the host", done = check?.setup?.isEmpty() == true) {
            when {
                check == null -> Note("Checking the host…")
                check.setup.isEmpty() -> Note("The host is ready.")
                else -> check.setup.forEach { CheckRow(it) }
            }
            LinkButton("Check Again", { scope.launch { model.checkHostAgain() } }, Modifier.testTag("getstarted.recheck"))
        }
        Step(2, "Add a Workspace", done = workspace != null) {
            if (workspace != null) {
                Text("${workspace.name} · ${workspace.root}", Modifier.testTag("getstarted.workspace"), color = Palette.textSecondary)
            } else {
                FirstWorkspace(check?.suggestedRoots.orEmpty().map { it.path to it.repos }, editor.saving) { name, root ->
                    scope.launch {
                        error = editor.save(listOf(SettingsOp.WorkspaceAdd(name, root)))
                        if (error == null) {
                            model.workspaces(host)
                            model.checkHostAgain()
                        }
                    }
                }
            }
        }
        Step(3, "Pick the agent", done = false) {
            val agents = check?.agents.orEmpty()
            if (agents.isEmpty()) Note("The host did not report its agents. Pick one in the Workspace's settings.")
            val command = workspace?.let { w -> editor.settings?.workspaces?.firstOrNull { it.name == w.name }?.agent?.command }
            // Unset runs Claude Code.
            val picked = workspace?.let { if (command == null) AgentKind.CLAUDE else AgentKind.of(command) }
            agents.forEach { agent ->
                AgentRow(
                    agent, picked == agent.kind,
                    pick = if (workspace == null || agent.state == AgentCheck.State.MISSING) null else {
                        {
                            if (command == null || AgentKind.of(command) != agent.kind) {
                                scope.launch {
                                    error = editor.save(listOf(SettingsOp.WorkspaceUpdate(workspace.name, agentCommand = Patch.Set(agent.kind.command))))
                                    if (error == null) model.workspaces(host)
                                }
                            }
                        }
                    },
                    logIn = { scope.launch { error = logIn(model, editor, agent.kind, nav, host) } },
                )
            }
        }
        PrimaryButton(
            "Start Your First Task",
            {
                if (workspace != null) {
                    model.getStarted = false
                    nav.newTask(TaskSeed(workspace = workspace.name, host = host))
                }
            },
            Modifier.testTag("getstarted.start"),
            enabled = workspace != null && !model.engineMissing,
        )
        error?.let { Text(it, Modifier.testTag("getstarted.error"), color = Theme.failure, style = MaterialTheme.typography.bodySmall) }
    }
}

/**
 * Opens the agent's login terminal on its default login (ADR 0103 §7), which first becomes a
 * subscription when none names that folder. Null when it opened, else why not.
 */
private suspend fun logIn(model: NextModel, editor: SettingsEditor, kind: AgentKind, nav: Nav, host: String?): String? {
    val subs = editor.settings?.subscriptions.orEmpty()
    var name = subs.firstOrNull { it.agent == kind.id && it.home == kind.home }?.name
    if (name == null) {
        name = if (subs.any { it.name == kind.command }) "${kind.command}-default" else kind.command
        editor.save(listOf(SettingsOp.SubscriptionAdd(SubscriptionSpec(name, kind.id, kind.home))))?.let { return it }
    }
    val t = model.startLogin(name, host) ?: return model.requestError ?: "The login terminal did not start."
    nav.open(t)
    return null
}

@Composable
private fun Step(n: Int, title: String, done: Boolean, content: @Composable () -> Unit) {
    Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
        Text(
            if (done) "✓  $title" else "$n.  $title",
            color = if (done) Theme.connected else Palette.text,
            style = MaterialTheme.typography.titleSmall,
        )
        content()
    }
}

@Composable
private fun Note(text: String) {
    Text(text, color = Palette.textSecondary, style = MaterialTheme.typography.bodyMedium)
}

/** The Workspace's folder, from the suggested ones or typed, and its name. */
@Composable
private fun FirstWorkspace(suggested: List<Pair<String, Int>>, saving: Boolean, add: (String, String) -> Unit) {
    var name by remember { mutableStateOf("") }
    var root by remember { mutableStateOf("") }
    Note("A Workspace is a folder of repos your agents work in.")
    suggested.forEach { (path, repos) ->
        Row(verticalAlignment = Alignment.CenterVertically) {
            RadioButton(
                root == path,
                {
                    root = path
                    name = path.substringAfterLast('/')
                },
                Modifier.testTag("getstarted.root.$path"),
            )
            Text("$path · ${if (repos == 1) "1 repo" else "$repos repos"}")
        }
    }
    Field(root, { root = it }, "Folder on the host", "getstarted.rootField", placeholder = "~/Projects")
    Field(name, { name = it }, "Name", "getstarted.name")
    SecondaryButton(
        "Add Workspace", { add(name.trim(), root.trim()) }, Modifier.testTag("getstarted.add"),
        enabled = name.isNotBlank() && root.isNotBlank() && !saving,
    )
}

/** One open check: what is wrong, and the fix to run on the host. */
@Composable
private fun CheckRow(item: HostCheckItem) {
    Column(Modifier.testTag("getstarted.check.${item.id}"), verticalArrangement = Arrangement.spacedBy(2.dp)) {
        Text(item.title, color = if (item.state == CheckState.FAIL) Theme.failure else Theme.attention)
        item.detail?.let { Text(it, color = Palette.textSecondary, style = MaterialTheme.typography.bodySmall) }
        item.fix?.let { FixLine(it, item.id) }
    }
}

/** A fix's text, and its command with Copy. */
@Composable
private fun FixLine(fix: CheckFix, id: String) {
    val context = LocalContext.current
    Text(fix.text, style = MaterialTheme.typography.bodySmall)
    fix.command?.let { command ->
        Row(verticalAlignment = Alignment.CenterVertically) {
            SelectionContainer(Modifier.weight(1f)) {
                Text(command, fontFamily = FontFamily.Monospace, style = MaterialTheme.typography.bodySmall)
            }
            LinkButton("Copy", {
                context.getSystemService(ClipboardManager::class.java)?.setPrimaryClip(ClipData.newPlainText("command", command))
            }, Modifier.testTag("getstarted.copy.$id"))
        }
    }
}

/** Claude Code or Codex: picked or not, and its login. [pick] is null when it cannot be picked. */
@Composable
private fun AgentRow(agent: AgentCheck, picked: Boolean, pick: (() -> Unit)?, logIn: () -> Unit) {
    Column {
        Row(verticalAlignment = Alignment.CenterVertically) {
            RadioButton(picked, { pick?.invoke() }, Modifier.testTag("getstarted.agent.${agent.kind.command}"), enabled = pick != null)
            Text(agent.kind.title, Modifier.weight(1f))
            when (agent.state) {
                AgentCheck.State.READY -> Text("Logged in", color = Theme.connected, style = MaterialTheme.typography.bodySmall)
                AgentCheck.State.LOGGED_OUT -> SecondaryButton("Log In", logIn, Modifier.testTag("getstarted.login.${agent.kind.command}"))
                AgentCheck.State.MISSING -> Text("Not installed", color = Palette.textSecondary, style = MaterialTheme.typography.bodySmall)
            }
        }
        if (agent.state == AgentCheck.State.MISSING) agent.item.fix?.let { FixLine(it, agent.kind.command) }
    }
}
