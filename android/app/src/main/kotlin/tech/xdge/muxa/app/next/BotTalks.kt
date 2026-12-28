package tech.xdge.muxa.app.next

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.lifecycle.compose.currentStateAsState
import tech.xdge.muxa.app.ui.Icons
import tech.xdge.muxa.app.ui.Palette
import tech.xdge.muxa.v2.BotTalk
import tech.xdge.muxa.v2.BotTalkState
import tech.xdge.muxa.v2.WorkThread

// Where the user's messages to a Workspace's Bot stand (ADR 0141). The host knows which Project or
// Thread each was written in; on an older one nothing shows here.

private fun NextModel.talks(at: WorkspaceBotPlace): List<BotTalk> =
    connections.connection(at.host)?.workspaceBots?.firstOrNull { it.workspace == at.workspace }?.talks.orEmpty()

/** What was written in the Project's page, or in the Workspace without a Project. */
fun NextModel.talkAt(p: ProjectPlace): BotTalkState? =
    talks(p.at).firstOrNull { it.thread == null && it.project == p.project }?.known

fun NextModel.talkAbout(thread: WorkThread): BotTalkState? {
    val c = hostOf(thread.id) ?: return null
    val at = WorkspaceBotPlace(c.key, thread.workspace ?: return null)
    return talks(at).firstOrNull { talk -> talk.thread?.let(c::qualify) == thread.id }?.known
}

/** The user saw the answer; every device hides its mark. When it fails the mark stays, and the next look tries again. */
suspend fun NextModel.readTalk(at: WorkspaceBotPlace, project: String?, thread: String?) {
    val client = connections.connection(at.host)?.client ?: return
    runCatching { client.workspaceRead(at.workspace, project, thread?.let { connections.route(it)?.second }) }
}

val BotTalkState.title: String
    get() = when (this) {
        BotTalkState.WAITING -> "Bot needs you"
        BotTalkState.WORKING -> "Bot working"
        BotTalkState.QUEUED -> "Bot busy, in line"
        BotTalkState.UNREAD -> "New reply"
    }

/** The same in a sentence, where the answer will show. */
val BotTalkState.sentence: String
    get() = when (this) {
        BotTalkState.WAITING -> "The Bot waits for you in Chat."
        BotTalkState.WORKING -> "The Bot works on your message."
        BotTalkState.QUEUED -> "The Bot has your message and works on something else first."
        BotTalkState.UNREAD -> "The Bot answered. Open Chat to read it."
    }

val BotTalkState.color: Color
    get() = when (this) {
        BotTalkState.WAITING -> TaskState.NEEDS_YOU.color
        BotTalkState.WORKING -> TaskState.WORKING.color
        BotTalkState.QUEUED -> Palette.textSecondary
        BotTalkState.UNREAD -> Palette.accent
    }

/** The mark of a Project's or a Thread's row. */
@Composable
fun BotTalkMark(state: BotTalkState) {
    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(5.dp)) {
        Dot(state.color, 7.dp)
        Text(state.title, fontSize = 12.5.sp, color = state.color, maxLines = 1)
    }
}

/** The last message from a page and the Bot's answer, or where it stands. A tap opens the Bot's chat. */
@Composable
fun BotAnswerCard(said: String?, reply: String?, standing: String, tag: String, modifier: Modifier = Modifier, open: () -> Unit) {
    val shape = RoundedCornerShape(12.dp)
    Row(
        modifier.fillMaxWidth().clip(shape).background(Palette.raised).border(1.dp, Palette.border, shape)
            .clickable(role = Role.Button, onClickLabel = "Open the chat", onClick = open)
            .padding(horizontal = 14.dp, vertical = 10.dp).testTag(tag),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(4.dp)) {
            said?.let { Text("You: $it", fontSize = 12.5.sp, color = Palette.textSecondary, maxLines = 1, overflow = TextOverflow.Ellipsis) }
            Text(
                reply ?: standing,
                fontSize = 14.sp, color = if (reply == null) Palette.textSecondary else Palette.text, maxLines = 4, overflow = TextOverflow.Ellipsis,
            )
        }
        Icon(Icons.chevron, null, Modifier.size(16.dp), tint = Palette.textTertiary)
    }
}

/** Marks the answer to what was written in the [thread], else in the [project], as read while it is [shown] in front of the user. */
@Composable
fun ReadsBotTalk(model: NextModel, at: WorkspaceBotPlace, project: String?, thread: String?, shown: Boolean) {
    val looks by LocalLifecycleOwner.current.lifecycle.currentStateAsState()
    val state = if (thread != null) model.threadById(thread)?.let(model::talkAbout) else model.talkAt(ProjectPlace(at, project))
    val reads = shown && looks == Lifecycle.State.RESUMED && state == BotTalkState.UNREAD
    LaunchedEffect(reads) { if (reads) model.readTalk(at, project, thread) }
}
