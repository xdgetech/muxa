package tech.xdge.muxa.app.next

import androidx.compose.runtime.Composable
import tech.xdge.muxa.v2.InboxItem
import tech.xdge.muxa.v2.Terminal

/**
 * What the agent behind a Blocked item asks, and its choices, so the user
 * answers from the Inbox (ADR 0121).
 */
@Composable
fun ItemWaiting(model: NextModel, item: InboxItem, openTerminal: (Terminal) -> Unit, onDone: () -> Unit) {
    val terminal = model.terminals.firstOrNull { it.id == item.terminal && it.live } ?: return
    AgentPrompt(model, terminal, openTerminal, onDone)
}

/** What a live agent asks, and its choices. The user picks; muxa only sends it. */
@Composable
fun AgentPrompt(model: NextModel, terminal: Terminal, openTerminal: (Terminal) -> Unit, onDone: () -> Unit) {
    val chat = rememberChat(model, terminal)
    NeedsYouBar(
        chat?.prompt,
        { model.answer(it, terminal, onDone) },
        openTerminal = { openTerminal(terminal) },
    )
}
