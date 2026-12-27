package tech.xdge.muxa.app.next

import android.text.format.DateUtils
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.wrapContentHeight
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
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.ui.draw.drawWithContent
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.BlendMode
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.CompositingStrategy
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import tech.xdge.muxa.app.ui.LinkButton
import tech.xdge.muxa.app.ui.Palette
import tech.xdge.muxa.v2.HistoryFold
import tech.xdge.muxa.v2.ThreadEntry
import tech.xdge.muxa.v2.WorkThread

/**
 * What was said in a Thread, the oldest first. A long one shows how it began and its newest entries;
 * the user opens the rest, and a long entry, on the spot (ADR 0135).
 */
@Composable
fun ThreadHistory(id: String, thread: WorkThread, log: List<ThreadEntry>) {
    if (log.isEmpty()) return
    var showsAll by rememberSaveable(id) { mutableStateOf(false) }
    val hidden = if (showsAll) null else HistoryFold.hidden(log.size)
    // A few entries a frame: 200 long ones at once would stop the page for seconds.
    var drawn by remember(id) { mutableIntStateOf(0) }
    LaunchedEffect(id, log.size, showsAll) { while (drawn < log.size) withFrameNanos { drawn += LOG_ENTRIES_A_FRAME } }
    ItemBox("History", Modifier) {
        if (hidden == null) {
            for (e in log.take(drawn)) LogEntry(e, thread)
        } else {
            for (e in log.take(hidden.first)) LogEntry(e, thread)
            ShowAll(hidden.count()) {
                drawn = 0
                showsAll = true
            }
            for (e in log.drop(hidden.last + 1)) LogEntry(e, thread)
        }
    }
}

@Composable
private fun ShowAll(count: Int, show: () -> Unit) {
    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp)) {
        Box(Modifier.weight(1f).height(1.dp).background(Palette.border))
        LinkButton("Show $count more", show, Modifier.testTag("thread.log.showall"))
        Box(Modifier.weight(1f).height(1.dp).background(Palette.border))
    }
}

@Composable
private fun LogEntry(e: ThreadEntry, thread: WorkThread) {
    val title = if (thread.tasks.size > 1) thread.tasks.firstOrNull { it.terminal == e.terminal }?.title else null
    val time = DateUtils.getRelativeTimeSpanString(e.at * 1000).toString()
    Column(Modifier.fillMaxWidth().padding(vertical = 5.dp).testTag("thread.log.${e.kind}")) {
        Text(listOfNotNull(e.heading, title, time).joinToString(" · "), fontSize = 12.sp, color = Palette.textTertiary)
        e.text?.takeIf { it.isNotEmpty() }?.let { Clipped { MarkdownText(it, fontSize = 14.sp, lineBreaks = true) } }
    }
}

/** The top of a long text, with a button for the rest. */
@Composable
private fun Clipped(content: @Composable () -> Unit) {
    var full by remember { mutableIntStateOf(0) }
    var open by remember { mutableStateOf(false) }
    val long = with(LocalDensity.current) { full.toDp() } > LIMIT + SLACK
    Box(if (long && !open) Modifier.heightIn(max = LIMIT).clipToBounds().fadesOut() else Modifier) {
        Box(Modifier.wrapContentHeight(Alignment.Top, unbounded = true).onSizeChanged { full = it.height }) { content() }
    }
    if (long) LinkButton(if (open) "Show Less" else "Show More", { open = !open }, Modifier.testTag("thread.log.more"))
}

/** Says that the text goes on. */
private fun Modifier.fadesOut() = graphicsLayer(compositingStrategy = CompositingStrategy.Offscreen).drawWithContent {
    drawContent()
    val top = size.height - 32.dp.toPx()
    drawRect(Brush.verticalGradient(listOf(Color.Black, Color.Transparent), top, size.height), Offset(0f, top), blendMode = BlendMode.DstIn)
}

/** About 8 lines at 14 sp. */
private val LIMIT = 168.dp

/** A little more than the limit shows whole: the button would take the room it saves. */
private val SLACK = 60.dp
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
