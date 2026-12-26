package tech.xdge.muxa.app.next

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.rotate
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.launch
import tech.xdge.muxa.app.ui.Icons
import tech.xdge.muxa.app.ui.LinkButton
import tech.xdge.muxa.app.ui.LocalPhoneLayout
import tech.xdge.muxa.app.ui.Palette
import tech.xdge.muxa.app.ui.SecondaryButton
import tech.xdge.muxa.v2.Terminal
import tech.xdge.muxa.v2.WorkThread

/**
 * Work (ADR 0127): one Workspace at a time, a message to its Bot, then its Threads by Project.
 * A phone shows the list or one Thread, a tablet both.
 */
@Composable
fun Work(model: NextModel, nav: Nav) {
    var picked by rememberSaveable { mutableStateOf<String?>(null) }
    val page: @Composable (String, Modifier) -> Unit = { id, m ->
        key(id) {
            Column(m.verticalScroll(rememberScrollState()).padding(16.dp), verticalArrangement = Arrangement.spacedBy(14.dp)) {
                ThreadPage(model, id, nav.newTask, nav.open)
            }
        }
    }
    val shown = picked
    if (LocalPhoneLayout.current) {
        if (shown == null) {
            PhoneTabs(nav) {
                LargeTitle("Work")
                // With several hosts, one status line each on top (ADR 0109 §9).
                if (model.several) HostSummary(model, nav.hostResources, Modifier.padding(horizontal = 12.dp, vertical = 4.dp), card = true)
                Box(Modifier.weight(1f)) { WorkList(model, nav, null) { picked = it } }
            }
        } else {
            BackHandler { picked = null }
            Column(Modifier.fillMaxSize().imePadding()) {
                IconButton({ picked = null }, Modifier.padding(start = 4.dp).testTag("work.back")) {
                    Icon(Icons.backChevron, "Work", tint = Palette.accent)
                }
                page(shown, Modifier.weight(1f).fillMaxWidth())
            }
        }
        return
    }
    Row(Modifier.fillMaxSize()) {
        Sidebar(model, nav) {
            Box(Modifier.weight(1f)) {
                WorkList(model, nav, shown.takeIf { nav.task == null }) {
                    nav.closeTask()
                    picked = it
                }
            }
        }
        val side = Modifier.weight(1f).fillMaxHeight()
        when {
            nav.task != null -> nav.task.invoke(side)
            shown != null -> page(shown, side)
            else -> Box(side) { Empty("Select a Thread") }
        }
    }
}

@Composable
private fun WorkList(model: NextModel, nav: Nav, picked: String?, open: (String) -> Unit) {
    val groups = TerminalGroups.of(model.terminals, model.paused)
    val stateOf = { t: WorkThread -> workState(t, model.inbox.items, groups) }
    val places = model.workPlaces
    val place = model.lastWorkspaceBot?.takeIf { it in places } ?: places.firstOrNull()
    // Settings may have changed the Projects since.
    LaunchedEffect(place?.host) { place?.let { model.workspaces(it.host) } }
    Column(
        Modifier.fillMaxSize().imePadding().verticalScroll(rememberScrollState()).padding(horizontal = 12.dp, vertical = 4.dp).testTag("work.list"),
        verticalArrangement = Arrangement.spacedBy(14.dp),
    ) {
        if (place == null) {
            Text("This host has no Workspace yet. Add one in Settings.", color = Palette.textSecondary)
            SecondaryButton("New Task", { nav.newTask(TaskSeed()) }, Modifier.testTag("home.newtask"), enabled = model.isConnected)
        } else {
            if (places.size > 1) {
                WorkspacePicker(model, place, places) { p -> model.openThreads(p).count { stateOf(it) == TaskState.NEEDS_YOU } }
            }
            key(place) {
                BotMessageField(model, place, null, nav.newTask)
                Threads(model, place, groups, stateOf, picked, open)
            }
        }
        val outside = model.tasksOutsideWork(groups)
        if (outside.isNotEmpty()) Section("Other Tasks", outside.size) { TerminalCard(model, outside, groups, nav.open) }
        if (groups.others.isNotEmpty()) OtherTerminals(model, groups, nav.open)
    }
}

@Composable
private fun WorkspacePicker(model: NextModel, place: WorkspaceBotPlace, places: List<WorkspaceBotPlace>, waiting: (WorkspaceBotPlace) -> Int) {
    var menu by remember { mutableStateOf(false) }
    Box {
        SecondaryButton("${model.titleOf(place)} ▾", { menu = true }, Modifier.testTag("work.workspace"))
        DropdownMenu(menu, { menu = false }) {
            for (p in places) {
                val n = waiting(p)
                DropdownMenuItem(
                    { Text(model.titleOf(p) + if (n > 0) " · $n need you" else "") },
                    {
                        menu = false
                        model.lastWorkspaceBot = p
                    },
                    Modifier.testTag("work.workspace.${model.titleOf(p)}"),
                )
            }
        }
    }
}

@Composable
private fun Threads(
    model: NextModel,
    place: WorkspaceBotPlace,
    groups: TerminalGroups,
    stateOf: (WorkThread) -> TaskState,
    picked: String?,
    open: (String) -> Unit,
) {
    var showDone by rememberSaveable { mutableStateOf(false) }
    val work = model.workGroups(place, stateOf)
    val card: @Composable (List<WorkThread>) -> Unit = { threads ->
        RowCard(threads) { t -> ThreadRow(model, t, stateOf(t), groups, t.id == picked) { open(t.id) } }
    }
    for (g in work) {
        // One group without a Project needs no title.
        if (g.project == null && work.size == 1) card(g.threads) else Section(g.project ?: "No Project", g.threads.size) { card(g.threads) }
    }
    if (work.isEmpty()) {
        Text(
            "No work is open in ${place.workspace}. Write what you want done, and the Bot starts it.",
            fontSize = 14.sp, color = Palette.textSecondary,
        )
    }
    val done = model.doneThreads(place)
    if (done.isNotEmpty()) {
        LinkButton(if (showDone) "Hide Done" else "Show Done (${done.size})", { showDone = !showDone }, Modifier.testTag("work.done"))
        if (showDone) card(done)
    }
}

/** A titled group of the list. */
@Composable
private fun Section(title: String, count: Int, content: @Composable () -> Unit) {
    Column {
        SectionHeader(title, Palette.textSecondary, count)
        content()
    }
}

@Composable
private fun <T> RowCard(rows: List<T>, row: @Composable (T) -> Unit) {
    val shape = RoundedCornerShape(14.dp)
    Column(Modifier.fillMaxWidth().clip(shape).background(Palette.raised).border(1.dp, Palette.border, shape)) {
        rows.forEachIndexed { i, r ->
            if (i > 0) HorizontalDivider(color = Palette.divider)
            row(r)
        }
    }
}

/** A Thread: what it waits for, its title, and how far it is. */
@Composable
private fun ThreadRow(model: NextModel, thread: WorkThread, state: TaskState, groups: TerminalGroups, picked: Boolean, open: () -> Unit) {
    val plan = thread.plan?.takeIf { it.isOpen }
    val detail = when {
        plan != null -> "Plan: ${plan.steps.count { it.state == "accepted" }} of ${plan.steps.size} steps done"
        thread.tasks.size > 1 -> "${thread.tasks.size} Tasks"
        else -> groups.tasks.firstOrNull { it.id == thread.tasks.firstOrNull()?.terminal }?.place
    }
    Row(
        Modifier.fillMaxWidth().heightIn(min = 48.dp).background(if (picked) Palette.picked else Color.Transparent)
            .semantics { selected = picked }
            .clickable(role = Role.Button, onClick = open)
            .alpha(if (model.isLive(thread.id)) 1f else DIMMED)
            .padding(horizontal = 14.dp, vertical = 8.dp)
            .testTag("work.thread.${thread.id}"),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        Dot(state.color)
        Column(Modifier.weight(1f)) {
            Text(thread.title, maxLines = 2, overflow = TextOverflow.Ellipsis)
            detail?.let { Text(it, fontSize = 12.sp, color = Palette.textTertiary, maxLines = 1, overflow = TextOverflow.Ellipsis) }
        }
        Text(state.title.lowercase(), fontSize = 12.5.sp, color = state.color)
    }
}

/** The live terminals that are no Task's, closed at first. */
@Composable
private fun OtherTerminals(model: NextModel, groups: TerminalGroups, open: (Terminal) -> Unit) {
    var shown by rememberSaveable { mutableStateOf(false) }
    Column {
        Row(
            Modifier.fillMaxWidth().heightIn(min = 48.dp)
                .clickable(role = Role.Button) { shown = !shown }
                .semantics { stateDescription = if (shown) "Expanded" else "Collapsed" }
                .testTag("terminals.other"),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Box(Modifier.weight(1f)) { SectionHeader("Other terminals", Palette.textTertiary, groups.others.size) }
            Icon(Icons.chevron, null, Modifier.size(16.dp).rotate(if (shown) 90f else 0f), tint = Palette.textTertiary)
        }
        if (shown) TerminalCard(model, groups.others, groups, open)
    }
}

@Composable
private fun TerminalCard(model: NextModel, list: List<Terminal>, groups: TerminalGroups, open: (Terminal) -> Unit) {
    RowCard(list) { TerminalRow(model, it, groups, open) }
}

/** A terminal with its place and state; a Task's row has Pause or Resume in its menu. */
@Composable
private fun TerminalRow(model: NextModel, t: Terminal, groups: TerminalGroups, open: (Terminal) -> Unit) {
    val state = groups.stateOf(t)
    val live = model.isLive(t.id)
    TaskMenu(model, t.takeIf { live && it.isTask }, groups, { if (live) open(t) }) { pressable ->
        Row(
            Modifier.fillMaxWidth().heightIn(min = 48.dp).then(pressable).pausedState(state)
                .alpha(if (live && state != TaskState.PAUSED) 1f else DIMMED)
                .padding(horizontal = 14.dp, vertical = 6.dp)
                .testTag("terminal.${t.id}"),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            Dot(state.color)
            Column(Modifier.weight(1f)) {
                Text(t.title, maxLines = 1, overflow = TextOverflow.Ellipsis)
                TaskChips(t, "terminal.${t.id}")
                t.place?.let { Text(it, fontSize = 12.sp, color = Palette.textTertiary, maxLines = 1, overflow = TextOverflow.Ellipsis) }
            }
            model.markOf(t.id)?.let { HostMark(it, Modifier.testTag("terminal.${t.id}.host")) }
            if (state != TaskState.UNKNOWN) Text(state.title.lowercase(), fontSize = 12.5.sp, color = state.color)
        }
    }
}

/**
 * A row that opens on a tap and shows its Task's menu on a long press; [task] is null for a row
 * without a menu. The row puts the given modifier where it takes the touch.
 */
@Composable
fun TaskMenu(model: NextModel, task: Terminal?, groups: TerminalGroups, open: () -> Unit, showsThread: Boolean = true, row: @Composable (Modifier) -> Unit) {
    var shown by remember { mutableStateOf(false) }
    val menu = task?.let { model.rowMenu(it, groups) {} }?.let { if (showsThread) it else it.copy(thread = null) }
    Box {
        row(
            if (menu == null) {
                Modifier.clickable(role = Role.Button, onClick = open)
            } else {
                Modifier.combinedClickable(role = Role.Button, onLongClickLabel = "Task actions", onLongClick = { shown = true }, onClick = open)
            },
        )
        menu?.let { TaskRowMenu(it, shown) { shown = false } }
    }
}

/** Says Paused to a screen reader, which does not see the dimming. */
fun Modifier.pausedState(state: TaskState?): Modifier =
    if (state == TaskState.PAUSED) semantics { stateDescription = TaskState.PAUSED.title } else this

/**
 * A line to the Workspace's Bot, about [thread] when it has one. Its menu has the Bot's chat and
 * New Task. On a host without Workspace Bots only New Task is there.
 */
@Composable
fun BotMessageField(model: NextModel, place: WorkspaceBotPlace, thread: WorkThread?, newTask: (TaskSeed) -> Unit) {
    val scope = rememberCoroutineScope()
    val part = if (thread == null) "work" else "thread"
    val newTaskTag = if (thread == null) "home.newtask" else "thread.newtask"
    val seed = TaskSeed(workspace = place.workspace, host = place.host, thread = thread)
    if (place !in model.workspaceBotPlaces) {
        SecondaryButton("New Task", { newTask(seed) }, Modifier.testTag(newTaskTag), enabled = model.isConnected)
        return
    }
    var draft by rememberSaveable { mutableStateOf("") }
    var sending by remember { mutableStateOf(false) }
    var sent by remember { mutableStateOf(false) }
    var failed by remember { mutableStateOf(false) }
    var menu by remember { mutableStateOf(false) }
    fun openChat() {
        model.openWorkspaceBot = WorkspaceBotLink(place, thread?.id)
    }
    Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            Box {
                BoxedIconButton(Icons.add, "More", { menu = true }, Modifier.testTag("$part.more"))
                DropdownMenu(menu, { menu = false }) {
                    DropdownMenuItem({ Text("Open the Bot's Chat") }, { menu = false; openChat() }, Modifier.testTag("$part.openchat"))
                    DropdownMenuItem({ Text("New Task") }, { menu = false; newTask(seed) }, Modifier.testTag(newTaskTag))
                }
            }
            MessageField(
                draft, { draft = it }, if (thread == null) "Write what you want done" else "Write about this Thread", round = false,
                send = {
                    val text = draft.trim()
                    sending = true
                    failed = false
                    scope.launch {
                        sent = model.tellWorkspaceBot(text, place, thread?.id)
                        if (sent) draft = "" else failed = true
                        sending = false
                    }
                },
                Modifier.weight(1f), enabled = !sending, tag = part, description = "Message the Workspace Bot",
            )
        }
        if (sent) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text("The Bot has your message.", fontSize = 13.sp, color = Palette.textSecondary)
                LinkButton("Open Chat", ::openChat, Modifier.testTag("$part.chat"))
            }
        }
        if (failed) TaskRequestError(model)
    }
}

private const val DIMMED = 0.55f
