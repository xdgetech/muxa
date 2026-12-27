package tech.xdge.muxa.app.next

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import tech.xdge.muxa.app.ui.LinkButton
import tech.xdge.muxa.app.ui.Palette
import tech.xdge.muxa.v2.InboxItem
import tech.xdge.muxa.v2.Terminal
import tech.xdge.muxa.v2.WorkThread

/**
 * What waits for the user in a Thread, first on its page: each item with the actions it has in the
 * Inbox, and each agent that asks.
 */
@Composable
fun ThreadWaiting(model: NextModel, thread: WorkThread, waits: ThreadWaits, newTask: (TaskSeed) -> Unit, open: (Terminal) -> Unit) {
    if (waits.count == 0) return
    val scope = rememberCoroutineScope()
    val actions = remember(model, scope) { ItemActionState(model, scope) }
    fun title(terminal: String?) = thread.tasks.firstOrNull { it.terminal == terminal }?.title
    Text(
        if (waits.count == 1) "Waits for you" else "${waits.count} things wait for you", Modifier.testTag("thread.waits"),
        fontSize = 13.sp, fontWeight = FontWeight.SemiBold, color = TaskState.NEEDS_YOU.color,
    )
    for (t in waits.agents) key(t.id) {
        Column(Modifier.testTag("thread.asks.${t.id}"), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Text(title(t.id) ?: t.title, fontSize = 13.sp, color = Palette.textSecondary)
            AgentPrompt(model, t, open) {}
        }
    }
    // An item of a plan is the Bot's.
    for (item in waits.items) key(item.id) {
        WaitingItem(model, item, title(item.terminal) ?: "Workspace Bot", waits.count == 1, actions, newTask, open)
    }
}

/** The only thing that waits shows all of it; else a tap does, so every item's actions stay in view. */
@Composable
private fun WaitingItem(
    model: NextModel,
    item: InboxItem,
    from: String,
    alone: Boolean,
    actions: ItemActionState,
    newTask: (TaskSeed) -> Unit,
    open: (Terminal) -> Unit,
) {
    var expanded by remember { mutableStateOf(false) }
    val full = alone || expanded
    // The plan below says it with its steps.
    val note = item.note?.takeIf { model.planToAnswer(item) == null }
    val shape = RoundedCornerShape(12.dp)
    Column(
        Modifier.testTag("thread.wait.${item.id}").fillMaxWidth().background(Palette.surface, shape).border(1.dp, Palette.border, shape).padding(14.dp),
        verticalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            KindChip(item.kind, waiting = item.waiting)
            Text(
                from, Modifier.weight(1f).testTag("thread.wait.${item.id}.task"), fontSize = 13.sp, color = Palette.textSecondary,
                maxLines = 1, overflow = TextOverflow.Ellipsis,
            )
            if (!alone) LinkButton(if (expanded) "Less" else "Details", { expanded = !expanded }, Modifier.testTag("thread.wait.${item.id}.details"))
        }
        Text(item.title, fontSize = 16.sp, fontWeight = FontWeight.SemiBold)
        if (!full) note?.let { Text(it, fontSize = 14.sp, maxLines = 2, overflow = TextOverflow.Ellipsis) }
        if (item.waiting) ItemWaiting(model, item, open) {}
        // Above the report, which can be long.
        ItemActions(model, item, actions, open, newTask, showsThread = false) {}
        if (full) {
            note?.let { MarkdownText(it, Modifier.testTag("detail.note")) }
            ItemFiles(model, item)
            ItemOffers(model, item, open = true, actions, open, newTask) {}
        }
    }
}
