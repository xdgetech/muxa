package tech.xdge.muxa.app.next

import android.text.format.DateUtils
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.runtime.withFrameNanos
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import tech.xdge.muxa.app.ui.Icons
import tech.xdge.muxa.app.ui.Palette
import tech.xdge.muxa.app.ui.SecondaryButton
import tech.xdge.muxa.v2.Terminal
import tech.xdge.muxa.v2.ThreadEntry
import tech.xdge.muxa.v2.ThreadRecord
import tech.xdge.muxa.v2.ThreadTask
import tech.xdge.muxa.v2.WorkThread

/**
 * A Thread (ADR 0123, 0132): what happened last, its outputs, and how to decide at the bottom; then
 * the plan, the Tasks and what was said. It scrolls itself.
 */
@Composable
fun ThreadPage(model: NextModel, id: String, modifier: Modifier, newTask: (TaskSeed) -> Unit, open: (Terminal) -> Unit) {
    val thread = model.threadById(id)
    var record by remember(id) { mutableStateOf<ThreadRecord?>(null) }
    LaunchedEffect(id, model.threadsChanged(id)) { model.threadRecord(id)?.let { record = it } }
    // Settings may have changed the Projects since.
    LaunchedEffect(id) { model.hostOf(id)?.key?.let { model.workspaces(it) } }
    if (thread == null) {
        Text("This Thread is not on the host any more.", modifier.padding(16.dp), color = Palette.textSecondary)
        return
    }
    val groups = TerminalGroups.of(model.terminals, model.paused)
    val waits = waits(thread, model.inbox.items, groups)
    val topics = ThreadTopic.of(thread, waits, groups)
    var pickedId by rememberSaveable(id) { mutableStateOf<String?>(null) }
    // What waited is gone once it is answered; then the first of the rest is next.
    val picked = topics.firstOrNull { it.id == pickedId } ?: topics.first()
    val draft = rememberSaveable(id, saver = ThreadDraft.Saver) { ThreadDraft() }
    var output by remember(id) { mutableStateOf<Pair<List<ThreadOutput>, ThreadOutput>?>(null) }
    var chat by remember(id) { mutableStateOf(false) }
    BoxWithConstraints(modifier) {
        val wide = maxWidth >= 560.dp
        Column {
            Column(
                Modifier.weight(1f).verticalScroll(rememberScrollState()).padding(16.dp).testTag("thread.page"),
                verticalArrangement = Arrangement.spacedBy(14.dp),
            ) {
                Heading(model, thread, picked, groups, wide, newTask, open) { chat = true }
                ThreadCards(model, thread, topics, picked, waits.count, record, open) { pickedId = it.id }
                ThreadOutputs(model, thread, picked, record) { files, first -> output = files to first }
                thread.plan?.takeIf { it.answer == null || thread.done }?.let { PlanBox(model, thread, it) }
                if (thread.tasks.isNotEmpty()) ItemBox("Tasks", Modifier) { for (t in thread.tasks) ThreadTaskRow(model, t, open) }
                History(id, thread, record?.log.orEmpty())
            }
            ThreadDock(model, thread, picked, topics.size > 1, draft, wide, newTask, open)
        }
        output?.let { (files, first) ->
            val close = { output = null }
            OutputViewer(model, thread, files, first, close) { shown ->
                // The file's own Task when it waits: Approve must be about what is on screen.
                val about = topics.firstOrNull { it.agent == shown.terminal } ?: picked
                ThreadDock(model, thread, about, topics.size > 1, draft, wide, { close(); newTask(it) }, { close(); open(it) }, close)
            }
        }
        if (chat) ThreadChat(model, thread, picked.agent, { chat = false; open(it) }) { chat = false }
    }
}

/** The title with the page's own actions: beside it, or in the menu of a phone. */
@Composable
private fun Heading(
    model: NextModel,
    thread: WorkThread,
    topic: ThreadTopic,
    groups: TerminalGroups,
    wide: Boolean,
    newTask: (TaskSeed) -> Unit,
    open: (Terminal) -> Unit,
    openChat: () -> Unit,
) {
    var menu by remember { mutableStateOf(false) }
    // The picked card's Task, or the newest one that still opens.
    val agent = (listOfNotNull(topic.agent) + thread.tasks.reversed().map { it.terminal })
        .firstNotNullOfOrNull { id -> groups.tasks.firstOrNull { it.id == id } }
    val bot = model.botPlace(thread)
    val closing = remember(model, thread.id) { ThreadClosing(model, thread.id) }
    LoseThreadWorkDialog(closing)
    Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        Column(Modifier.weight(1f)) {
            Text(thread.title, Modifier.testTag("thread.title"), fontSize = 19.sp, fontWeight = FontWeight.SemiBold)
            val state = if (closing.closing) "Closing…" else if (thread.done) "Done" else "Open"
            Text(
                listOfNotNull(thread.workspace, state).joinToString(" · "),
                Modifier.testTag("thread.state"), fontSize = 13.sp, color = Palette.textSecondary,
            )
        }
        if (wide) {
            if (agent != null) SecondaryButton("Open Task", { open(agent) }, Modifier.testTag("thread.opentask"))
            if (!thread.done) SecondaryButton("Mark Done", { closing.markDone() }, Modifier.testTag("thread.done"), enabled = !closing.closing)
        }
        SecondaryButton("Chat", openChat, Modifier.testTag("thread.chat"))
        Box {
            BoxedIconButton(Icons.more, "More", { menu = true }, Modifier.testTag("thread.more"))
            DropdownMenu(menu, { menu = false }) {
                @Composable fun item(text: String, tag: String, act: () -> Unit) =
                    DropdownMenuItem({ Text(text) }, { menu = false; act() }, Modifier.testTag(tag))
                if (!wide && agent != null) item("Open Task", "thread.opentask") { open(agent) }
                if (!wide && !thread.done && !closing.closing) item("Mark Done", "thread.done") { closing.markDone() }
                if (bot != null) item("Open the Bot's Chat", "thread.openchat") { model.openWorkspaceBot = WorkspaceBotLink(bot, thread.id) }
                if (!thread.done) item("New Task", "thread.newtask") { newTask(model.taskSeed(thread)) }
            }
        }
    }
    // The Project the Thread's next Tasks get their memory from (ADR 0126).
    val projects = model.projectsFor(thread)
    if (projects.isNotEmpty() || thread.project != null) {
        ProjectMenu(projects, thread.project, "No Project", "thread.project") { model.moveThread(thread.id, it) }
    }
}

/** A Task whose agent is live or paused opens; the others only have their title. */
@Composable
private fun ThreadTaskRow(model: NextModel, task: ThreadTask, open: (Terminal) -> Unit) {
    val groups = TerminalGroups.of(model.terminals, model.paused)
    val agent = groups.tasks.firstOrNull { it.id == task.terminal }
    val state = agent?.let(groups::stateOf)
    val color = state?.color ?: Palette.textTertiary
    val row: @Composable (Modifier) -> Unit = { touch ->
        Row(
            touch.fillMaxWidth().heightIn(min = 48.dp).pausedState(state).testTag("thread.task.${task.terminal}"),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            Dot(color)
            Text(task.title, Modifier.weight(1f))
            Text(if (task.closed) "closed" else state?.title?.lowercase() ?: "ended", fontSize = 12.5.sp, color = color)
        }
    }
    if (agent == null) row(Modifier) else TaskMenu(model, agent, groups, { open(agent) }, showsThread = false, row)
}

@Composable
private fun History(id: String, thread: WorkThread, log: List<ThreadEntry>) {
    // A few entries a frame: 200 long ones at once would stop the page for seconds.
    var drawn by remember(id) { mutableIntStateOf(0) }
    LaunchedEffect(id, log.size) { while (drawn < log.size) withFrameNanos { drawn += LOG_ENTRIES_A_FRAME } }
    if (log.isNotEmpty()) ItemBox("History", Modifier) { for (e in log.take(drawn)) LogEntry(e, thread) }
}

@Composable
private fun LogEntry(e: ThreadEntry, thread: WorkThread) {
    val title = if (thread.tasks.size > 1) thread.tasks.firstOrNull { it.terminal == e.terminal }?.title else null
    val time = DateUtils.getRelativeTimeSpanString(e.at * 1000).toString()
    Column(Modifier.fillMaxWidth().padding(vertical = 5.dp).testTag("thread.log.${e.kind}")) {
        Text(listOfNotNull(e.heading, title, time).joinToString(" · "), fontSize = 12.sp, color = Palette.textTertiary)
        e.text?.takeIf { it.isNotEmpty() }?.let { MarkdownText(it, fontSize = 14.sp, lineBreaks = true) }
    }
}

private const val LOG_ENTRIES_A_FRAME = 3

/** The entry's kind in words; a kind a newer host added stays as it is. */
private val ThreadEntry.heading: String
    get() = when (kind) {
        "task" -> "Task started"
        "review" -> "Review asked"
        "reply" -> "You replied"
        "message" -> "You wrote to the Bot"
        "bot-reply" -> "The Bot replied"
        "plan" -> "The Bot proposed a plan"
        "plan-approved" -> "You approved the plan"
        "plan-stopped" -> "You stopped the plan"
        "accepted" -> "Step accepted"
        "failed" -> "Step failed"
        "asked" -> "The Bot asked you"
        "approved" -> "Approved"
        "closed" -> "Closed"
        else -> kind
    }
