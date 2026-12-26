package tech.xdge.muxa.app.next

import android.text.format.DateUtils
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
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
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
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

/** A Thread (ADR 0123): its Tasks, what was said, a new Task in it, and Done. */
@Composable
fun ThreadSheet(model: NextModel, id: String, close: () -> Unit, newTask: (TaskSeed) -> Unit, open: (Terminal) -> Unit) {
    val phone = LocalPhoneLayout.current
    val thread = model.threadById(id)
    var log by remember(id) { mutableStateOf(emptyList<ThreadEntry>()) }
    LaunchedEffect(id, model.threadsChanged(id)) { model.threadLog(id)?.let { log = it } }
    // Settings may have changed the Projects since.
    LaunchedEffect(id) { model.hostOf(id)?.key?.let { model.workspaces(it) } }
    Dialog(close, DialogProperties(usePlatformDefaultWidth = false)) {
        Surface(
            (if (phone) Modifier.fillMaxSize() else Modifier.widthIn(max = 600.dp).heightIn(max = 720.dp)).testTag("thread.sheet"),
            shape = MaterialTheme.shapes.large,
            color = if (phone) Palette.ground else Palette.surface,
        ) {
            Column(Modifier.safeDrawingPadding().padding(16.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Text("Thread", Modifier.weight(1f), style = MaterialTheme.typography.titleLarge)
                    LinkButton("Close", close, Modifier.testTag("thread.close"))
                }
                if (thread == null) {
                    Text("This Thread is not on the host any more.", color = Palette.textSecondary)
                    return@Column
                }
                Column(Modifier.verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(14.dp)) {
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
                    Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                        PrimaryButton("New Task", {
                            close()
                            newTask(TaskSeed(workspace = thread.workspace, host = model.hostOf(thread.id)?.key, thread = thread))
                        }, Modifier.testTag("thread.newtask"))
                        val host = model.hostOf(thread.id)?.key
                        val place = thread.workspace?.let { w -> host?.let { WorkspaceBotPlace(it, w) } }
                        if (!thread.done && place != null && place in model.workspaceBotPlaces) {
                            SecondaryButton("Ask the Bot", {
                                close()
                                model.openWorkspaceBot = WorkspaceBotLink(place, thread.id)
                            }, Modifier.testTag("thread.bot"))
                        }
                        SecondaryButton(
                            if (thread.done) "Open Again" else "Mark Done",
                            { model.setThread(thread.id, !thread.done) }, Modifier.testTag("thread.done"),
                        )
                    }
                    model.requestError?.let { Text(it, fontSize = 13.sp, color = Theme.failure) }
                    thread.plan?.let { PlanBox(model, thread, it) }
                    if (thread.tasks.isNotEmpty()) ItemBox("Tasks", Modifier) {
                        for (t in thread.tasks) {
                            ThreadTaskRow(model, t) {
                                close()
                                open(it)
                            }
                        }
                    }
                    if (log.isNotEmpty()) ItemBox("History", Modifier) { for (e in log) LogEntry(e, thread) }
                }
            }
        }
    }
}

/** A Task whose agent is live or paused opens; the others only have their title. */
@Composable
private fun ThreadTaskRow(model: NextModel, task: ThreadTask, open: (Terminal) -> Unit) {
    val groups = TerminalGroups.of(model.terminals, model.paused)
    val agent = groups.tasks.firstOrNull { it.id == task.terminal }
    val state = agent?.let(groups::stateOf)
    val color = state?.color ?: Palette.textTertiary
    Row(
        (if (agent == null) Modifier else Modifier.clickable { open(agent) })
            .fillMaxWidth().heightIn(min = 48.dp).testTag("thread.task.${task.terminal}"),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        Dot(color)
        Text(task.title, Modifier.weight(1f))
        Text(if (task.closed) "closed" else state?.title?.lowercase() ?: "ended", fontSize = 12.5.sp, color = color)
    }
}

@Composable
private fun LogEntry(e: ThreadEntry, thread: WorkThread) {
    val title = if (thread.tasks.size > 1) thread.tasks.firstOrNull { it.terminal == e.terminal }?.title else null
    val time = DateUtils.getRelativeTimeSpanString(e.at * 1000).toString()
    Column(Modifier.fillMaxWidth().padding(vertical = 5.dp).testTag("thread.log.${e.kind}")) {
        Text(listOfNotNull(e.heading, title, time).joinToString(" · "), fontSize = 12.sp, color = Palette.textTertiary)
        e.text?.takeIf { it.isNotEmpty() }?.let { Text(it, fontSize = 14.sp) }
    }
}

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

/** The title over a Thread's Tasks in a list; it opens the Thread. */
@Composable
fun ThreadHeader(thread: WorkThread, open: () -> Unit) {
    HorizontalDivider(color = Palette.divider)
    Row(
        Modifier.fillMaxWidth().clickable(onClick = open).heightIn(min = 48.dp).padding(horizontal = 14.dp).testTag("thread.${thread.id}"),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Text(
            thread.title, fontSize = 13.5.sp, fontWeight = FontWeight.Medium, color = Palette.textSecondary,
            maxLines = 1, overflow = TextOverflow.Ellipsis,
        )
    }
}
