package tech.xdge.muxa.app.next

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.layout.widthIn
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import kotlinx.coroutines.launch
import tech.xdge.muxa.app.ui.DestructiveButton
import tech.xdge.muxa.app.ui.Icons
import tech.xdge.muxa.app.ui.LinkButton
import tech.xdge.muxa.app.ui.LocalPhoneLayout
import tech.xdge.muxa.app.ui.Palette
import tech.xdge.muxa.app.ui.SecondaryButton
import tech.xdge.muxa.app.ui.Theme
import tech.xdge.muxa.v2.BotScope
import tech.xdge.muxa.v2.Terminal
import tech.xdge.muxa.v2.WorkspaceBotAction

/** The Bot's newest actions shown; the Thread has the whole history. */
private const val SHOWN_ACTIONS = 3

/**
 * The Workspace Bot (ADR 0124): one lasting talk per Workspace. The user writes
 * what they want; the Bot starts a Task or replies to one, and the rows above
 * the talk show what it did.
 */
@Composable
fun WorkspaceBotSheet(model: NextModel, link: WorkspaceBotLink, close: () -> Unit, open: (Terminal) -> Unit) {
    val phone = LocalPhoneLayout.current
    var place by remember(link) { mutableStateOf(link.place ?: model.lastWorkspaceBot?.takeIf { it in model.workspaceBotPlaces } ?: model.workspaceBotPlaces.firstOrNull()) }
    // Stays picked until the user changes it: an answer to the Bot's question is about the same Thread.
    var thread by remember(link) { mutableStateOf(link.thread) }
    LaunchedEffect(place) { place?.let { model.lastWorkspaceBot = it } }
    Dialog(close, DialogProperties(usePlatformDefaultWidth = false)) {
        Surface(
            (if (phone) Modifier.fillMaxSize() else Modifier.widthIn(max = 680.dp).heightIn(max = 820.dp)).testTag("workspacebot.sheet"),
            shape = MaterialTheme.shapes.large,
            color = if (phone) Palette.ground else Palette.surface,
        ) {
            Column(Modifier.safeDrawingPadding().imePadding().padding(16.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Text("Workspace Bot", Modifier.weight(1f), style = MaterialTheme.typography.titleLarge)
                    LinkButton("Close", close, Modifier.testTag("workspacebot.close"))
                }
                val at = place
                if (at == null) {
                    Text("This host has no Workspace yet.", color = Palette.textSecondary)
                    return@Column
                }
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    Pick(model.titleOf(at), "workspacebot.workspace", model.workspaceBotPlaces.map { it to model.titleOf(it) }) {
                        if (it != at) thread = null
                        place = it
                    }
                    val threads = listOf<Pair<String?, String>>(null to "Let the Bot pick") + model.openThreads(at).map { it.id to it.title }
                    Pick(thread?.let(model::threadById)?.title ?: "Any Thread", "workspacebot.thread", threads) {
                        if (thread == null && it != null) {
                            model.drafts.move(model.draft(DraftTarget.Bot(at, null)), model.draft(DraftTarget.Bot(at, it)))
                        }
                        thread = it
                    }
                }
                val chat = model.workspaceBot(at)?.let { key(it.id) { rememberChat(model, it) } }
                key(at) {
                    WorkspaceBotTalk(model, at, thread?.let { BotScope.Thread(it) } ?: BotScope.Workspace, chat, model.draft(DraftTarget.Bot(at, thread)), open = {
                        close()
                        open(it)
                    })
                }
            }
        }
    }
}

@Composable
private fun <T> Pick(shown: String, tag: String, choices: List<Pair<T, String>>, pick: (T) -> Unit) {
    var menu by remember { mutableStateOf(false) }
    Box {
        SecondaryButton(shown, { menu = true }, Modifier.widthIn(max = 200.dp).testTag(tag))
        DropdownMenu(menu, { menu = false }) {
            for ((value, title) in choices) {
                DropdownMenuItem({ Text(title) }, {
                    menu = false
                    pick(value)
                })
            }
        }
    }
}

/**
 * What the Bot did, then the conversation, or a first message when its agent does not run. The
 * caller follows [chat]; [scope] is where the user writes (ADR 0128), and whose actions show.
 */
@Composable
fun ColumnScope.WorkspaceBotTalk(
    model: NextModel,
    place: WorkspaceBotPlace,
    scope: BotScope,
    chat: ChatLink?,
    draft: MessageDraft,
    open: (Terminal) -> Unit,
) {
    val thread = (scope as? BotScope.Thread)?.id
    val project = (scope as? BotScope.Project)?.name
    for (a in model.workspaceBotActions(place, scope, SHOWN_ACTIONS).reversed()) ActionRow(model, a, open)
    val bot = model.workspaceBot(place)
    ReadsBotTalk(model, place, project, thread, shown = bot == null || chat?.entries != null)
    val images = draft.images
    var terminal by remember { mutableStateOf(false) }
    if (bot != null && terminal) {
        BackHandler { terminal = false }
        LinkButton("Back to Chat", { terminal = false }, Modifier.testTag("workspacebot.chat"))
        Box(Modifier.weight(1f)) { TerminalPane(model, bot.id) }
        return
    }
    if (bot != null) {
        if (chat != null) ChatView(chat, Modifier.weight(1f).fillMaxWidth())
        val waits = bot.status?.state in setOf("blocked", "waiting")
        if (chat?.prompt != null || waits) {
            NeedsYouBar(chat?.prompt, { model.answer(it, bot) {} }, openTerminal = { terminal = true })
        }
    } else {
        Text(
            "Write what you want done in ${place.workspace}, such as “The login fails after an hour”. The Bot starts a Task for it, " +
                "or tells the Task that works on it. You review the result in the Inbox.",
            Modifier.weight(1f), fontSize = 14.sp, color = Palette.textSecondary,
        )
    }
    key(draft) {
        MessageField(
            draft.text, { draft.text = it }, "Message the Workspace Bot", round = false, enabled = !draft.sending, images = images,
            refusal = model.botTakes(place.host)::refusal,
            send = { text ->
                images.error = null
                // Not the field's scope: the user may leave while the host answers.
                model.scope.launch {
                    draft.send {
                        images.send(text, ImageRecipient.Bot(place.host), model) { message, kept ->
                            model.tellWorkspaceBot(message, place, thread, project, kept)
                        }
                    }
                }
            },
        )
    }
    TaskRequestError(model)
}

/** A Task the Bot started or replied to, with Open and Close, or why the host refused. */
@Composable
private fun ActionRow(model: NextModel, a: WorkspaceBotAction, open: (Terminal) -> Unit) {
    val groups = TerminalGroups.of(model.terminals, model.paused)
    val task = groups.tasks.firstOrNull { it.id == a.terminal }
    val scope = rememberCoroutineScope()
    var asking by remember(a) { mutableStateOf(false) }
    var loss by remember(a) { mutableStateOf<String?>(null) }
    fun closeTask(id: String, force: Boolean) {
        asking = false
        loss = null
        scope.launch { loss = model.closeTask(id, force) }
    }
    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        Dot(if (a.error != null) Theme.failure else task?.let { groups.stateOf(it).color } ?: Palette.textTertiary)
        Column(Modifier.weight(1f).testTag("workspacebot.action.${a.kind}")) {
            Text(a.heading, fontSize = 13.5.sp, maxLines = 2)
            a.error?.let { Text(it, fontSize = 12.5.sp, color = Theme.failure) }
        }
        if (task != null) {
            LinkButton("Open", { open(task) }, Modifier.testTag("workspacebot.open.${task.id}"))
            if (a.kind == "start-task") LinkButton("Close", { asking = true }, Modifier.testTag("workspacebot.closetask.${task.id}"))
        }
    }
    if (task == null) return
    if (asking) {
        AlertDialog(
            onDismissRequest = { asking = false },
            title = { Text("Close “${a.title}”?") },
            text = { Text("Its agent stops and its worktree is removed.") },
            confirmButton = { DestructiveButton("Close Task", { closeTask(task.id, false) }, Modifier.testTag("closetask.confirm")) },
            dismissButton = { LinkButton("Cancel", { asking = false }) },
        )
    }
    loss?.let { why ->
        AlertDialog(
            onDismissRequest = { loss = null },
            title = { Text("Remove the worktree anyway?") },
            text = { Text(why) },
            confirmButton = { DestructiveButton("Remove Anyway", { closeTask(task.id, true) }) },
            dismissButton = { LinkButton("Cancel", { loss = null }) },
        )
    }
}

/**
 * Goes to Projects, whose message field finds the place by itself (ADR 0128); a long press has New
 * Task. While no host has a Workspace Bot it is New Task itself.
 */
@Composable
fun WorkspaceBotButton(model: NextModel, nav: Nav) {
    val round = LocalPhoneLayout.current
    if (model.workspaceBotPlaces.isEmpty()) {
        BoxedIconButton(Icons.add, "New Task", { nav.newTask(TaskSeed()) }, Modifier.testTag("home.newtask"), round)
        return
    }
    var menu by remember { mutableStateOf(false) }
    Box {
        BoxedIconButton(
            Icons.ask, "Message the Bot", {
                nav.work.write()
                nav.go(Section.WORK)
            },
            Modifier.testTag("workspacebot.open"), round, onLongClick = { menu = true },
        )
        DropdownMenu(menu, { menu = false }) {
            DropdownMenuItem({ Text("New Task") }, { menu = false; nav.newTask(TaskSeed()) }, Modifier.testTag("workspacebot.newtask"))
        }
    }
}
