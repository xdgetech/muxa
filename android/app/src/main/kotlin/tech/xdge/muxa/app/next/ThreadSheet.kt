package tech.xdge.muxa.app.next

import android.text.format.DateUtils
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.runtime.withFrameNanos
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import tech.xdge.muxa.app.ui.LinkButton
import tech.xdge.muxa.app.ui.LocalPhoneLayout
import tech.xdge.muxa.app.ui.Palette
import tech.xdge.muxa.app.ui.PrimaryButton
import tech.xdge.muxa.app.ui.SecondaryButton
import tech.xdge.muxa.app.ui.Theme
import tech.xdge.muxa.v2.Terminal
import tech.xdge.muxa.v2.ThreadEntry
import tech.xdge.muxa.v2.ThreadTask
import tech.xdge.muxa.v2.WorkThread

/** A Thread over another place, such as the Inbox or Focus. */
@Composable
fun ThreadSheet(model: NextModel, id: String, close: () -> Unit, newTask: (TaskSeed) -> Unit, open: (Terminal) -> Unit) {
    val phone = LocalPhoneLayout.current
    Dialog(close, DialogProperties(usePlatformDefaultWidth = false)) {
        Surface(
            (if (phone) Modifier.fillMaxSize() else Modifier.widthIn(max = 600.dp).heightIn(max = 720.dp)).testTag("thread.sheet"),
            shape = MaterialTheme.shapes.large,
            color = if (phone) Palette.ground else Palette.surface,
        ) {
            Column(Modifier.safeDrawingPadding().imePadding().padding(16.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Text("Thread", Modifier.weight(1f), style = MaterialTheme.typography.titleLarge)
                    LinkButton("Close", close, Modifier.testTag("thread.close"))
                }
                Column(Modifier.verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(14.dp)) {
                    ThreadPage(
                        model, id,
                        newTask = {
                            close()
                            newTask(it)
                        },
                        open = {
                            close()
                            open(it)
                        },
                    )
                }
            }
        }
    }
}

/** A Thread (ADR 0123): its Tasks, what was said, a message to the Bot about it, and Done. The caller scrolls it. */
@Composable
fun ThreadPage(model: NextModel, id: String, newTask: (TaskSeed) -> Unit, open: (Terminal) -> Unit) {
    val thread = model.threadById(id)
    var log by remember(id) { mutableStateOf(emptyList<ThreadEntry>()) }
    LaunchedEffect(id, model.threadsChanged(id)) { model.threadLog(id)?.let { log = it } }
    // A few entries a frame: 200 long ones at once would stop the page for seconds.
    var drawn by remember(id) { mutableIntStateOf(0) }
    LaunchedEffect(id, log.size) { while (drawn < log.size) withFrameNanos { drawn += LOG_ENTRIES_A_FRAME } }
    // Settings may have changed the Projects since.
    LaunchedEffect(id) { model.hostOf(id)?.key?.let { model.workspaces(it) } }
    if (thread == null) {
        Text("This Thread is not on the host any more.", color = Palette.textSecondary)
        return
    }
    Column {
        Text(thread.title, Modifier.testTag("thread.title"), fontSize = 19.sp, fontWeight = FontWeight.SemiBold)
        Text(
            listOfNotNull(thread.workspace, if (thread.done) "Done" else "Open").joinToString(" · "),
            Modifier.testTag("thread.state"), fontSize = 13.sp, color = Palette.textSecondary,
        )
    }
    // The Project the Thread's next Tasks get their memory from (ADR 0126).
    val projects = model.projectsFor(thread)
    if (projects.isNotEmpty() || thread.project != null) {
        ProjectMenu(projects, thread.project, "No Project", "thread.project") { model.moveThread(thread.id, it) }
    }
    val waits = waits(thread, model.inbox.items, TerminalGroups.of(model.terminals, model.paused))
    ThreadWaiting(model, thread, waits, newTask, open)
    val error: @Composable () -> Unit = {
        model.requestError?.let { Text(it, Modifier.testTag("thread.error"), fontSize = 13.sp, color = Theme.failure) }
    }
    if (waits.count > 0) error()
    thread.plan?.takeIf { it.answer != null }?.let { PlanBox(model, thread, it, answers = waits.plan || thread.done) }
    val host = model.hostOf(thread.id)?.key
    val place = thread.workspace?.let { w -> host?.let { WorkspaceBotPlace(it, w) } }
    // The Bot works on open Threads only; a new Task opens a done one again.
    val asks = !thread.done && place != null
    if (!thread.done && place != null) {
        BotMessageField(model, MessageTarget.About(place, thread), newTask, openChat = { model.openWorkspaceBot = WorkspaceBotLink(place, thread.id) })
    }
    Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
        if (!asks) {
            PrimaryButton("New Task", { newTask(TaskSeed(workspace = thread.workspace, host = host, thread = thread)) }, Modifier.testTag("thread.newtask"))
        }
        SecondaryButton(
            if (thread.done) "Open Again" else "Mark Done",
            { model.setThread(thread.id, !thread.done) }, Modifier.testTag("thread.done"),
        )
    }
    if (waits.count == 0) error()
    thread.plan?.takeIf { it.answer == null }?.let { PlanBox(model, thread, it, answers = false) }
    if (thread.tasks.isNotEmpty()) ItemBox("Tasks", Modifier) { for (t in thread.tasks) ThreadTaskRow(model, t, open) }
    if (log.isNotEmpty()) ItemBox("History", Modifier) { for (e in log.take(drawn)) LogEntry(e, thread) }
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
