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
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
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
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import tech.xdge.muxa.app.ui.Icons
import tech.xdge.muxa.app.ui.LinkButton
import tech.xdge.muxa.app.ui.LocalPhoneLayout
import tech.xdge.muxa.app.ui.Palette
import tech.xdge.muxa.v2.Terminal
import tech.xdge.muxa.v2.WorkThread

/**
 * Projects (ADR 0128): the Projects of every Workspace, a Project's page, and a Thread. A phone shows
 * one of them, a tablet the list beside the picked one.
 */
@Composable
fun Work(model: NextModel, nav: Nav) {
    val work = nav.work
    val project = work.project
    val thread = work.thread
    if (LocalPhoneLayout.current) {
        if (project == null && thread == null) {
            PhoneTabs(nav) {
                LargeTitle("Projects")
                // With several hosts, one status line each on top (ADR 0109 §9).
                if (model.several) HostSummary(model, nav.hostResources, Modifier.padding(horizontal = 12.dp, vertical = 4.dp), card = true)
                Box(Modifier.weight(1f)) { WorkList(model, nav, showsPicked = false) }
            }
        } else {
            BackHandler(onBack = work::back)
            Column(Modifier.fillMaxSize()) {
                BackButton(if (thread != null && project != null) model.titleOf(project) else "Projects", work::back)
                Detail(model, nav, Modifier.weight(1f).fillMaxWidth())
            }
        }
        return
    }
    Row(Modifier.fillMaxSize()) {
        Sidebar(model, nav) { Box(Modifier.weight(1f)) { WorkList(model, nav, showsPicked = nav.task == null) } }
        val side = Modifier.weight(1f).fillMaxHeight()
        if (nav.task != null) {
            nav.task.invoke(side)
        } else {
            Column(side) {
                if (thread != null && project != null) {
                    BackHandler(onBack = work::back)
                    BackButton(model.titleOf(project), work::back)
                }
                Detail(model, nav, Modifier.weight(1f).fillMaxWidth())
            }
        }
    }
}

@Composable
private fun BackButton(to: String, back: () -> Unit) {
    TextButton(back, Modifier.padding(start = 4.dp).heightIn(min = 48.dp).testTag("work.back")) {
        Icon(Icons.backChevron, "Back", Modifier.size(18.dp), tint = Palette.accent)
        Text(to, color = Palette.accent)
    }
}

/** The picked Thread, or the picked Project. */
@Composable
private fun Detail(model: NextModel, nav: Nav, modifier: Modifier) {
    val project = nav.work.project
    val thread = nav.work.thread
    when {
        thread != null -> key(thread) {
            ThreadPage(model, thread, modifier.imePadding(), nav.newTask, nav.open)
        }
        project != null -> key(project) { ProjectPage(model, nav, project, modifier) }
        else -> Box(modifier) { Empty("Select a Project") }
    }
}

/** The Projects, each with the Threads that wait for the user or for the Bot, and a message whose place the host finds. */
@Composable
private fun WorkList(model: NextModel, nav: Nav, showsPicked: Boolean) {
    val groups = TerminalGroups.of(model.terminals, model.paused)
    val stateOf = { t: WorkThread -> workState(t, model.inbox.items, groups) }
    val places = model.workPlaces
    // Settings may have changed the Projects since.
    LaunchedEffect(Unit) { for (c in model.connections.connected) model.workspaces(c.key) }
    Column(Modifier.fillMaxSize().imePadding()) {
        Column(
            Modifier.weight(1f).fillMaxWidth().verticalScroll(rememberScrollState()).padding(horizontal = 12.dp, vertical = 4.dp).testTag("work.list"),
            verticalArrangement = Arrangement.spacedBy(14.dp),
        ) {
            if (places.isEmpty()) Text("This host has no Workspace yet. Add one in Settings.", color = Palette.textSecondary)
            for (g in model.projectGroups(stateOf)) ProjectCard(model, nav, g, groups, showsPicked, g.threads.filter { stateOf(it) == TaskState.NEEDS_YOU || model.talkAbout(it) != null })
            if (places.isNotEmpty()) NewProject(model, places, nav.workspaceSettings)
            val outside = model.tasksOutsideWork(groups)
            if (outside.isNotEmpty()) Section("Other Tasks", outside.size) { TerminalCard(model, outside, groups, nav.open) }
            if (groups.others.isNotEmpty()) OtherTerminals(model, groups, nav.open)
        }
        if (model.filingsShown.isNotEmpty()) {
            // They scroll: over a tablet's keyboard there is no room for every choice.
            Column(
                Modifier.weight(1f, fill = false).fillMaxWidth().topBorder().verticalScroll(rememberScrollState()).padding(start = 12.dp, end = 12.dp, top = 10.dp),
                verticalArrangement = Arrangement.spacedBy(10.dp),
            ) {
                FilingRows(model) {
                    nav.closeTask()
                    nav.work.openProject(it, chat = true)
                }
            }
        }
        val top = if (model.filingsShown.isEmpty()) Modifier.topBorder() else Modifier
        Box(top.fillMaxWidth().padding(horizontal = 12.dp, vertical = if (LocalPhoneLayout.current) 10.dp else 6.dp)) {
            BotMessageField(
                model, MessageTarget.Anywhere, nav.newTask,
                takesFocus = nav.work.wantsWriting, written = { nav.work.wantsWriting = false },
            )
        }
    }
}

/** A Project of the list: its name opens its page, and what waits for the user is one tap away. */
@Composable
private fun ProjectCard(model: NextModel, nav: Nav, group: ProjectGroup, groups: TerminalGroups, showsPicked: Boolean, waiting: List<WorkThread>) {
    val at = group.place.at
    val title = model.titleOf(group.place)
    // The Workspace only when there are several and it is not the title already.
    val workspace = model.titleOf(at).takeIf { model.workPlaces.size > 1 && it != title }
    val about = listOfNotNull(workspace, group.spec?.description).joinToString(" · ")
    val picked = showsPicked && nav.work.thread == null && nav.work.project == group.place
    val tag = model.connections.connection(at.host)?.qualify(group.place.tag) ?: group.place.tag
    val shape = RoundedCornerShape(14.dp)
    Column(Modifier.fillMaxWidth().clip(shape).background(Palette.raised).border(1.dp, Palette.border, shape)) {
        Row(
            Modifier.fillMaxWidth().background(if (picked) Palette.picked else Color.Transparent).semantics { selected = picked }
                .clickable(role = Role.Button) {
                    nav.closeTask()
                    nav.work.openProject(group.place)
                }
                .padding(14.dp).testTag("work.project.$tag"),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(3.dp)) {
                Text(title, fontSize = 16.sp, fontWeight = FontWeight.SemiBold)
                if (about.isNotEmpty()) Text(about, fontSize = 13.sp, color = Palette.textSecondary, maxLines = 2, overflow = TextOverflow.Ellipsis)
                Text(if (group.threads.isEmpty()) "Nothing open" else "${group.threads.size} open", fontSize = 13.sp, color = Palette.textSecondary)
            }
            model.talkAt(group.place)?.let { BotTalkMark(it) }
            Icon(Icons.chevron, null, Modifier.size(16.dp), tint = Palette.textTertiary)
        }
        for (t in waiting) {
            HorizontalDivider(color = Palette.divider)
            ThreadRow(model, t, "work.thread.${t.id}", workState(t, model.inbox.items, groups), groups, showsPicked && t.id == nav.work.thread) {
                nav.closeTask()
                nav.work.openThread(t.id)
            }
        }
    }
}

/** Projects are made in their Workspace's settings. */
@Composable
private fun NewProject(model: NextModel, places: List<WorkspaceBotPlace>, settings: (WorkspaceBotPlace) -> Unit) {
    var menu by remember { mutableStateOf(false) }
    Box {
        LinkButton("New Project", { places.singleOrNull()?.let(settings) ?: run { menu = true } }, Modifier.testTag("work.newproject"))
        DropdownMenu(menu, { menu = false }) {
            for (p in places) {
                DropdownMenuItem({ Text("In ${model.titleOf(p)}") }, {
                    menu = false
                    settings(p)
                }, Modifier.testTag("work.newproject.${model.titleOf(p)}"))
            }
        }
    }
}

/** The Threads of a Project's page. */
@Composable
fun ThreadCard(model: NextModel, threads: List<WorkThread>, groups: TerminalGroups, open: (String) -> Unit) {
    RowCard(threads) { t ->
        ThreadRow(model, t, "project.thread.${t.id}", workState(t, model.inbox.items, groups), groups, picked = false) { open(t.id) }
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

/** A Thread: what it waits for, its title, and how far it is. A tablet can show one in the list and on the page: [tag] tells them apart. */
@Composable
private fun ThreadRow(model: NextModel, thread: WorkThread, tag: String, state: TaskState, groups: TerminalGroups, picked: Boolean, open: () -> Unit) {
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
            .testTag(tag),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        Dot(state.color)
        Column(Modifier.weight(1f)) {
            Text(thread.title, maxLines = 2, overflow = TextOverflow.Ellipsis)
            if (state == TaskState.NEEDS_YOU) {
                Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                    Text(waitReason(thread, model.inbox.items, groups), fontSize = 12.5.sp, color = state.color)
                    workingBeside(thread, groups)?.let { Text("· $it", fontSize = 12.5.sp, color = TaskState.WORKING.color) }
                }
            }
            detail?.let { Text(it, fontSize = 12.sp, color = Palette.textTertiary, maxLines = 1, overflow = TextOverflow.Ellipsis) }
        }
        val talk = model.talkAbout(thread)
        // Needs you: the reason says it already.
        if (talk != null) BotTalkMark(talk) else if (state != TaskState.NEEDS_YOU) Text(state.title.lowercase(), fontSize = 12.5.sp, color = state.color)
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

private const val DIMMED = 0.55f
