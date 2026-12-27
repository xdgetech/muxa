package tech.xdge.muxa.app.next

import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import kotlinx.coroutines.launch
import tech.xdge.muxa.app.ui.LinkButton
import tech.xdge.muxa.app.ui.Palette
import tech.xdge.muxa.v2.Terminal
import tech.xdge.muxa.v2.WorkThread

/**
 * The conversation with a Task's agent over its Thread (ADR 0132). The text goes through the host,
 * so no terminal need be on screen. [start] is the agent the user looked at.
 */
@Composable
fun ThreadChat(model: NextModel, thread: WorkThread, start: String?, open: (Terminal) -> Unit, close: () -> Unit) {
    // The host reads a conversation only while its agent runs.
    val agents = thread.tasks.mapNotNull { t -> model.terminals.firstOrNull { it.id == t.terminal && it.live } }
    var picked by remember { mutableStateOf(start) }
    var menu by remember { mutableStateOf(false) }
    val agent = agents.firstOrNull { it.id == picked } ?: agents.lastOrNull()
    fun title(a: Terminal) = thread.tasks.firstOrNull { it.terminal == a.id }?.title ?: a.title
    Dialog(close, DialogProperties(usePlatformDefaultWidth = false, decorFitsSystemWindows = false)) {
        Surface(Modifier.fillMaxSize(), color = Palette.ground) {
            Column(Modifier.safeDrawingPadding().imePadding()) {
                Row(Modifier.fillMaxWidth().padding(start = 16.dp, end = 4.dp), verticalAlignment = Alignment.CenterVertically) {
                    Text("Chat", Modifier.weight(1f), fontSize = 16.sp)
                    if (agents.size > 1 && agent != null) Box {
                        LinkButton("${title(agent)} ▾", { menu = true }, Modifier.testTag("thread.chat.task"))
                        DropdownMenu(menu, { menu = false }) {
                            for (a in agents) DropdownMenuItem({ Text(title(a)) }, { menu = false; picked = a.id })
                        }
                    }
                    LinkButton("Close", close, Modifier.testTag("thread.chat.close"))
                }
                HorizontalDivider(color = Palette.border)
                if (agent == null) {
                    Empty("No agent runs. The History of the Thread keeps what was said.")
                } else {
                    key(agent.id) { Talk(model, agent, open, Modifier.weight(1f)) }
                }
            }
        }
    }
}

@Composable
private fun Talk(model: NextModel, agent: Terminal, open: (Terminal) -> Unit, modifier: Modifier) {
    val chat = rememberChat(model, agent) ?: return
    val draft = rememberSaveable(saver = ThreadDraft.Saver) { ThreadDraft() }
    ChatView(chat, modifier)
    val groups = TerminalGroups.of(model.terminals, model.paused)
    if (chat.prompt != null || groups.stateOf(agent) == TaskState.NEEDS_YOU) {
        NeedsYouBar(chat.prompt, { model.answer(it, agent) {} }, Modifier.padding(horizontal = 12.dp), openTerminal = { open(agent) })
    }
    fun send(text: String) {
        if (draft.sending) return
        draft.sending = true
        model.scope.launch {
            try {
                if (draft.images.send(text, ImageRecipient.Task(agent.id), model) { message, _ -> model.tellTask(message, agent.id) }) draft.text = ""
            } finally {
                draft.sending = false
            }
        }
    }
    MessageField(
        draft.text, { draft.text = it }, "Reply, or tell it what to change", round = false, ::send, draft.images,
        Modifier.padding(horizontal = 12.dp, vertical = 8.dp), enabled = !draft.sending,
    )
    TaskRequestError(model)
}
