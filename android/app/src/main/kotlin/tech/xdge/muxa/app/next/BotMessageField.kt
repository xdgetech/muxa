package tech.xdge.muxa.app.next

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.launch
import tech.xdge.muxa.app.ui.Icons
import tech.xdge.muxa.app.ui.LinkButton
import tech.xdge.muxa.app.ui.LocalPhoneLayout
import tech.xdge.muxa.app.ui.Palette
import tech.xdge.muxa.app.ui.SecondaryButton

/** Where a line to a Workspace's Bot goes. [part] names the field's test tags. */
sealed interface MessageTarget {
    val part: String

    /** The host finds the place (ADR 0128). */
    data object Anywhere : MessageTarget {
        override val part = "work"
    }

    data class InProject(val place: ProjectPlace) : MessageTarget {
        override val part = "project"
    }
}

/**
 * A line to a Workspace's Bot (ADR 0127, 0128). Its menu has New Task, and the Bot's chat where the
 * place is known. On a host without Workspace Bots only New Task is there.
 */
@Composable
fun BotMessageField(
    model: NextModel,
    target: MessageTarget,
    newTask: (TaskSeed) -> Unit,
    openChat: () -> Unit = {},
    /** Moves the keyboard here once, then [written] says it did. */
    takesFocus: Boolean = false,
    written: () -> Unit = {},
) {
    val scope = rememberCoroutineScope()
    val part = target.part
    val newTaskTag = if (target == MessageTarget.Anywhere) "home.newtask" else "$part.newtask"
    val seed = when (target) {
        MessageTarget.Anywhere -> TaskSeed()
        is MessageTarget.InProject -> TaskSeed(workspace = target.place.at.workspace, host = target.place.at.host, project = target.place.project)
    }
    val hosts = model.writableHosts
    val host = hosts.firstOrNull { it.key == model.lastFilingHost } ?: hosts.firstOrNull()
    val canWrite = when (target) {
        MessageTarget.Anywhere -> host != null
        is MessageTarget.InProject -> target.place.at in model.workspaceBotPlaces
    }
    if (!canWrite) {
        SecondaryButton("New Task", { newTask(seed) }, Modifier.testTag(newTaskTag), enabled = model.isConnected)
        return
    }
    var draft by rememberSaveable { mutableStateOf("") }
    val images = remember { ComposerImages() }
    var sending by remember { mutableStateOf(false) }
    var sent by remember { mutableStateOf(false) }
    var failed by remember { mutableStateOf(false) }
    var menu by remember { mutableStateOf(false) }
    val focus = remember { FocusRequester() }
    val keyboard = LocalFocusManager.current
    LaunchedEffect(takesFocus) {
        if (takesFocus) {
            focus.requestFocus()
            written()
        }
    }
    // What became of the message shows above the field, where the keyboard leaves no room on a tablet.
    LaunchedEffect(sent) { if (sent && target == MessageTarget.Anywhere) keyboard.clearFocus() }
    val to = if (target is MessageTarget.InProject) target.place.at.host else host?.key
    val takes = model.botTakes(to)
    suspend fun deliver(text: String): Boolean = to != null && images.send(text, ImageRecipient.Bot(to), model) { message, kept ->
        when (target) {
            MessageTarget.Anywhere -> host != null && model.fileMessage(message, host, kept)
            is MessageTarget.InProject -> model.tellWorkspaceBot(message, target.place.at, null, target.place.project, kept)
        }
    }
    // A tablet's sidebar keeps its height for the list: the host shows once the user writes (ADR 0139).
    val compact = target == MessageTarget.Anywhere && !LocalPhoneLayout.current
    var focused by remember { mutableStateOf(false) }
    var picking by remember { mutableStateOf(false) }
    val showsHost = !compact || focused || picking || draft.isNotBlank() || images.picked.isNotEmpty()
    Column(Modifier.onFocusChanged { focused = it.hasFocus }, verticalArrangement = Arrangement.spacedBy(6.dp)) {
        if (target == MessageTarget.Anywhere && host != null && hosts.size > 1 && showsHost) {
            HostPick(host, hosts, picking, { picking = it }) { model.lastFilingHost = it.key }
        }
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(if (compact) 4.dp else 8.dp)) {
            Box {
                BoxedIconButton(Icons.add, "More", { menu = true }, Modifier.testTag("$part.more"))
                DropdownMenu(menu, { menu = false }) {
                    if (target != MessageTarget.Anywhere) {
                        DropdownMenuItem({ Text("Open the Bot's Chat") }, { menu = false; openChat() }, Modifier.testTag("$part.openchat"))
                    }
                    DropdownMenuItem({ Text("New Task") }, { menu = false; newTask(seed) }, Modifier.testTag(newTaskTag))
                }
            }
            MessageField(
                draft, { draft = it },
                when (target) {
                    MessageTarget.Anywhere -> "Write what you want done"
                    is MessageTarget.InProject -> "Write what you want done in ${model.titleOf(target.place)}"
                },
                round = false,
                send = send@{ text ->
                    // The host may have changed since the files were picked.
                    takes.refusal(images.names)?.let {
                        images.error = it
                        return@send
                    }
                    images.error = null
                    sending = true
                    failed = false
                    sent = false
                    scope.launch {
                        sent = deliver(text)
                        if (sent) draft = "" else failed = images.error == null
                        sending = false
                    }
                },
                images, Modifier.weight(1f), focus, enabled = !sending, tag = part, description = "Message the Workspace Bot",
                compact = compact, refusal = takes::refusal,
            )
        }
        // The list and a Project's page show what became of the message themselves, unless the host has no filings.
        val unseen = target == MessageTarget.Anywhere && host?.filings == null
        if (sent && unseen) Text("The Bot has your message.", fontSize = 13.sp, color = Palette.textSecondary)
        if (failed) TaskRequestError(model)
    }
}

/** The host that finds the place: its Workspaces are the ones it knows. */
@Composable
private fun HostPick(
    host: HostConnection,
    hosts: List<HostConnection>,
    menu: Boolean,
    showMenu: (Boolean) -> Unit,
    pick: (HostConnection) -> Unit,
) {
    Box {
        LinkButton("On ${host.title} ▾", { showMenu(true) }, Modifier.testTag("work.host"))
        DropdownMenu(menu, { showMenu(false) }) {
            for (h in hosts) {
                DropdownMenuItem({ Text(h.title) }, {
                    showMenu(false)
                    pick(h)
                }, Modifier.testTag("work.host.${h.title}"))
            }
        }
    }
}
