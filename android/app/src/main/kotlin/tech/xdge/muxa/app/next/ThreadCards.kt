package tech.xdge.muxa.app.next

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.wrapContentHeight
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.launch
import tech.xdge.muxa.app.ui.LinkButton
import tech.xdge.muxa.app.ui.Palette
import tech.xdge.muxa.app.ui.SecondaryButton
import tech.xdge.muxa.v2.Terminal
import tech.xdge.muxa.v2.ThreadRecord
import tech.xdge.muxa.v2.WorkThread

/**
 * What happened last in a Thread, in the agent's own words, or each thing that waits for the user.
 * The [picked] one shows whole; the page's field is about it.
 */
@Composable
fun ThreadCards(
    model: NextModel,
    thread: WorkThread,
    topics: List<ThreadTopic>,
    picked: ThreadTopic,
    waits: Int,
    record: ThreadRecord?,
    open: (Terminal) -> Unit,
    pick: (ThreadTopic) -> Unit,
) {
    Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
        Text(
            when (waits) {
                0 -> "What happened last"
                1 -> "Waits for you"
                else -> "$waits things wait for you"
            },
            Modifier.testTag(if (waits > 0) "thread.waits" else "thread.last"), fontSize = 13.sp,
            fontWeight = if (waits > 0) FontWeight.SemiBold else null,
            color = if (waits > 0) TaskState.NEEDS_YOU.color else Palette.textSecondary,
        )
        for (t in topics) key(t.id) {
            if (t.id == picked.id) Picked(model, thread, t, record, topics.size > 1, open) else Other(model, thread, t) { pick(t) }
        }
    }
}

/** A card the user did not pick, on a few lines. */
@Composable
private fun Other(model: NextModel, thread: WorkThread, topic: ThreadTopic, pick: () -> Unit) {
    Column(
        Modifier.fillMaxWidth().background(Palette.surface, SHAPE).border(1.dp, Palette.border, SHAPE).clip(SHAPE).clickable(onClick = pick)
            .testTag("thread.wait.${topic.id}").padding(14.dp),
        verticalArrangement = Arrangement.spacedBy(6.dp),
    ) {
        Source(model, thread, topic, Modifier)
        if (topic is ThreadTopic.Item) {
            Text(topic.item.title, fontSize = 15.sp, fontWeight = FontWeight.Medium)
            topic.item.note?.let { Text(it, fontSize = 14.sp, color = Palette.textSecondary, maxLines = 1, overflow = TextOverflow.Ellipsis) }
        }
    }
}

/** The chip and whose card it is. */
@Composable
private fun Source(model: NextModel, thread: WorkThread, topic: ThreadTopic, modifier: Modifier) {
    val groups = TerminalGroups.of(model.terminals, model.paused)
    val state = groups.tasks.firstOrNull { it.id == topic.agent }?.let(groups::stateOf)
    Row(modifier, verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        when (topic) {
            is ThreadTopic.Item -> KindChip(topic.item.kind, waiting = topic.item.waiting)
            is ThreadTopic.Asks, ThreadTopic.Plan -> Dot(TaskState.NEEDS_YOU.color)
            is ThreadTopic.Task -> Dot(state?.color ?: Palette.textTertiary)
            ThreadTopic.Rest -> Dot(if (thread.done) TaskState.DONE.color else Palette.textTertiary)
        }
        Text(
            when {
                topic is ThreadTopic.Task -> "${topic.task.title} · ${state?.title?.lowercase() ?: "ended"}"
                topic == ThreadTopic.Rest && thread.done -> "Done"
                else -> thread.titleOf(topic)
            },
            Modifier.testTag("thread.wait.${topic.id}.task"), fontSize = 13.sp, color = Palette.textSecondary, maxLines = 1, overflow = TextOverflow.Ellipsis,
        )
    }
}

@Composable
private fun Picked(model: NextModel, thread: WorkThread, topic: ThreadTopic, record: ThreadRecord?, several: Boolean, open: (Terminal) -> Unit) {
    val said = topic.agent?.let { record?.lastWord(it) }?.text
    Column(
        Modifier.testTag("thread.wait.${topic.id}").fillMaxWidth().background(Palette.surface, SHAPE)
            .border(1.dp, if (several) Palette.accent else Palette.border, SHAPE).padding(14.dp),
        verticalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Source(model, thread, topic, Modifier.weight(1f))
            if (topic is ThreadTopic.Item) ItemMoreMenu(model, topic.item, inThread = true, open) {}
        }
        when (topic) {
            is ThreadTopic.Item -> {
                val item = topic.item
                val note = item.note
                Text(item.title, fontSize = 16.sp, fontWeight = FontWeight.SemiBold)
                val asks = model.asking(topic)
                when {
                    model.planToAnswer(item) != null -> Plan(model, thread)
                    asks != null -> LastReply(model, asks, note)
                    note != null -> key(note) { LongText(note, Modifier.testTag("detail.note")) }
                }
            }
            is ThreadTopic.Asks -> LastReply(model, topic.terminal, said)
            ThreadTopic.Plan -> Plan(model, thread)
            is ThreadTopic.Task -> {
                val agent = model.terminals.firstOrNull { it.id == topic.task.terminal && it.live }
                if (agent != null) LastReply(model, agent, said) else Word(said, record)
            }
            ThreadTopic.Rest -> Word(record?.lastWord()?.text, record)
        }
    }
}

@Composable
private fun Plan(model: NextModel, thread: WorkThread) {
    val scope = rememberCoroutineScope()
    PlanSteps(thread.plan ?: return)
    SecondaryButton("Stop Plan", { scope.launch { model.stopPlan(thread.id) } }, Modifier.testTag("plan.stop"))
}

@Composable
private fun Word(text: String?, record: ThreadRecord?) {
    if (text != null) {
        key(text) { LongText(text, Modifier.testTag("thread.word")) }
    } else if (record != null) {
        Text("Nothing to report yet.", fontSize = 14.sp, color = Palette.textSecondary)
    }
}

/** The last thing a live agent said, from its conversation; it follows the agent. [fallback] shows until it is here. */
@Composable
private fun LastReply(model: NextModel, terminal: Terminal, fallback: String?) {
    val chat = rememberChat(model, terminal)
    val reply = chat?.entries?.lastOrNull { it.kind == "assistant" && !it.text.isNullOrEmpty() }?.text ?: fallback
    if (reply == null) Text("No reply yet.", fontSize = 14.sp, color = Palette.textSecondary) else LongText(reply, Modifier.testTag("thread.word"))
}

/** Markdown that starts cut, so what comes after it stays in reach. */
@Composable
private fun LongText(text: String, modifier: Modifier) {
    var height by remember { mutableIntStateOf(0) }
    var open by remember { mutableStateOf(false) }
    val long = height > with(LocalDensity.current) { LIMIT.toPx() }
    Column {
        Box(if (open) Modifier else Modifier.heightIn(max = LIMIT).clipToBounds()) {
            MarkdownText(text, modifier.fillMaxWidth().wrapContentHeight(Alignment.Top, unbounded = true).onSizeChanged { height = it.height }, lineBreaks = true)
        }
        if (long) LinkButton(if (open) "Show Less" else "Read All", { open = !open }, Modifier.testTag("thread.readall"))
    }
}

private val LIMIT = 260.dp
private val SHAPE = RoundedCornerShape(12.dp)
