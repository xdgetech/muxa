package tech.xdge.muxa.app.next

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.RowScope
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.MutableState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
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
import tech.xdge.muxa.app.ui.Palette
import tech.xdge.muxa.app.ui.StateColors
import tech.xdge.muxa.app.ui.Theme
import tech.xdge.muxa.v2.LoopInfo
import tech.xdge.muxa.v2.Terminal

/**
 * A terminal's state as its program reports it (OSC 7501). [UNKNOWN] when it
 * reports none: muxa never guesses one (invariant 6). [PAUSED] is muxa's own:
 * the Task has no agent (ADR 0104).
 */
enum class TaskState(val title: String, val color: Color) {
    NEEDS_YOU("Needs you", StateColors.needsYou),
    DONE("Done", StateColors.done),
    WORKING("Working", StateColors.working),
    IDLE("Idle", StateColors.idle),
    UNKNOWN("No state", Palette.borderStrong),
    PAUSED("Paused", Palette.textTertiary),
}

val Terminal.state: TaskState
    get() = when (status?.state) {
        null -> TaskState.UNKNOWN
        in NextModel.WAITING -> TaskState.NEEDS_YOU
        "working" -> TaskState.WORKING
        "done" -> TaskState.DONE
        else -> TaskState.IDLE
    }

/** The Workspace a Task belongs to; null for terminals muxa did not start as a Task. */
val Terminal.workspace: String? get() = labels["muxa.workspace"]

/** Where a terminal works: its repo and kind of place, or its folder. */
val Terminal.place: String?
    get() {
        val repo = labels["muxa.repo"]?.substringAfterLast('/')
        return when {
            repo != null && branch != null -> "$repo · branch"
            else -> taskDir
        }
    }

/** The path over a Task's title in Focus, as the design's "xdge · muxa branch". */
fun Terminal.path(): String = listOfNotNull(workspace, place, status?.app).joinToString(" · ").ifEmpty { "Terminal" }
