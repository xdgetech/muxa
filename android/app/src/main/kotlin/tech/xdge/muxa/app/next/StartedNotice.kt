package tech.xdge.muxa.app.next

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.delay
import tech.xdge.muxa.app.ui.LinkButton
import tech.xdge.muxa.app.ui.Palette
import tech.xdge.muxa.v2.Terminal

/** Long enough to read and to reach with TalkBack. */
private const val SHOWN_MS = 8_000L

/** Says that a Task the user started runs; it does not open by itself (ADR 0127). */
@Composable
fun StartedNotice(task: Terminal, modifier: Modifier, close: () -> Unit, open: () -> Unit) {
    LaunchedEffect(task.id) {
        delay(SHOWN_MS)
        close()
    }
    val shape = RoundedCornerShape(12.dp)
    Row(
        modifier.widthIn(max = 480.dp).background(Palette.raised, shape).border(1.dp, Palette.borderStrong, shape)
            .padding(start = 14.dp, end = 4.dp).semantics { liveRegion = LiveRegionMode.Polite }.testTag("started.notice"),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        Dot(TaskState.WORKING.color)
        Text("Started “${task.title}”", Modifier.weight(1f, fill = false), fontSize = 14.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
        LinkButton("Open", open, Modifier.testTag("started.open"))
    }
}
