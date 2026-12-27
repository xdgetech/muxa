package tech.xdge.muxa.app.next

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.Saver
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.launch
import tech.xdge.muxa.app.ui.Palette
import tech.xdge.muxa.app.ui.PrimaryButton
import tech.xdge.muxa.app.ui.SecondaryButton
import tech.xdge.muxa.app.ui.Theme
import tech.xdge.muxa.v2.ItemKind
import tech.xdge.muxa.v2.Terminal
import tech.xdge.muxa.v2.WorkThread

/** What the user writes about a Thread: the page and an open output share it. */
class ThreadDraft {
    var text by mutableStateOf("")
    var sending by mutableStateOf(false)
    val images = ComposerImages()

    companion object {
        /** The text outlives the process; the images do not. */
        val Saver = Saver<ThreadDraft, String>({ it.text }, { ThreadDraft().apply { text = it } })
    }
}

/**
 * How the user decides, at the bottom of a Thread's page and of an open output: the main button of
 * [topic], and one field whose text goes where the topic says (ADR 0132). [wide] has room for both
 * in a row. [leave] runs once it worked, such as closing the output.
 */
@Composable
fun ThreadDock(
    model: NextModel,
    thread: WorkThread,
    topic: ThreadTopic,
    several: Boolean,
    draft: ThreadDraft,
    wide: Boolean,
    newTask: (TaskSeed) -> Unit,
    open: (Terminal) -> Unit,
    leave: () -> Unit = {},
) {
    val scope = rememberCoroutineScope()
    val actions = remember(model, scope) { ItemActionState(model, scope) }
    val agent = model.asking(topic)
    val writing = draft.text.isNotBlank() || draft.images.picked.isNotEmpty()
    // Without an agent it is the Bot's.
    val host = model.botPlace(thread)?.host
    val imageRefusal = if (topic.agent == null) model.imageRefusal(host) else null
    // Text asks for changes in a review, so it hides Approve.
    val changes = topic is ThreadTopic.Item && topic.item.kind == ItemKind.REVIEW
    val canWrite = when (topic) {
        is ThreadTopic.Item -> !topic.item.waiting
        is ThreadTopic.Asks -> false
        is ThreadTopic.Task -> true
        ThreadTopic.Plan, ThreadTopic.Rest -> model.botPlace(thread) != null
    }
    // Not the dock's scope: the field may leave with the topic while the host answers.
    fun send(text: String) {
        if (draft.sending) return
        // The images may have been picked for another card.
        if (draft.images.picked.isNotEmpty() && imageRefusal != null) {
            draft.images.error = imageRefusal
            return
        }
        draft.sending = true
        model.scope.launch {
            try {
                val to = topic.agent?.let(ImageRecipient::Task) ?: host?.let(ImageRecipient::Bot)
                val sent = to != null && draft.images.send(text, to, model) { message, kept -> model.tell(message, topic, thread, kept) }
                if (sent) {
                    draft.text = ""
                    leave()
                }
            } finally {
                draft.sending = false
            }
        }
    }
    Column(
        Modifier.fillMaxWidth().background(Palette.ground).topBorder().padding(horizontal = 16.dp, vertical = 10.dp).testTag("thread.dock"),
        verticalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        val main: @Composable (Modifier) -> Unit = { m -> MainButton(model, thread, topic, actions, m, leave) }
        val field: @Composable (Modifier) -> Unit = { m ->
            MessageField(
                draft.text, { draft.text = it }, prompt(thread, topic), round = false, ::send, draft.images, m,
                enabled = !draft.sending, tag = "thread", description = "Message", sendsBeside = !changes, imageRefusal = imageRefusal,
            )
        }
        val request: @Composable () -> Unit = {
            PrimaryButton("Request Changes", { send(draft.text.trim()) }, Modifier.testTag("thread.send"), enabled = !draft.sending && !draft.images.busy)
        }
        when {
            agent != null -> Column(Modifier.testTag("thread.asks.${agent.id}")) { AgentPrompt(model, agent, open) {} }
            thread.done -> Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                PrimaryButton("New Task", { newTask(model.taskSeed(thread)) }, Modifier.testTag("thread.newtask"))
                SecondaryButton("Open Again", { model.scope.launch { model.setThread(thread.id, false, false) } }, Modifier.testTag("thread.done"))
            }
            else -> {
                if (canWrite && (writing || several)) {
                    Text(
                        "To: ${thread.titleOf(topic)}", Modifier.testTag("thread.to"), fontSize = 13.sp, color = Palette.textSecondary,
                        maxLines = 1, overflow = TextOverflow.Ellipsis,
                    )
                }
                if (wide) {
                    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                        if (canWrite) field(Modifier.weight(1f))
                        if (!writing) main(Modifier) else if (changes) request()
                    }
                } else {
                    if (!writing) main(Modifier.fillMaxWidth())
                    if (canWrite) field(Modifier.fillMaxWidth())
                    if (writing && changes) Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.End) { request() }
                }
            }
        }
        model.requestError?.let { Text(it, Modifier.testTag("thread.error"), fontSize = 13.sp, color = Theme.failure) }
    }
    if (topic is ThreadTopic.Item) {
        actions.loss?.takeIf { it.first == topic.item.id }?.let { (_, message) -> LoseWorkDialog(topic.item, message, actions, leave) }
    }
}

/** Nothing for a Task that works: the user only writes to it. */
@Composable
private fun MainButton(model: NextModel, thread: WorkThread, topic: ThreadTopic, actions: ItemActionState, modifier: Modifier, leave: () -> Unit) {
    when (topic) {
        is ThreadTopic.Item -> {
            val plan = model.planToAnswer(topic.item)
            PrimaryButton(
                plan?.plan?.answer ?: topic.item.kind.mainAction,
                { if (plan != null) actions.approvePlan(plan, leave) else actions.main(topic.item, leave) },
                modifier.testTag("detail.main"), enabled = !actions.busy,
            )
        }
        ThreadTopic.Plan -> PrimaryButton(
            thread.plan?.answer ?: "Approve Plan", { actions.approvePlan(thread, leave) }, modifier.testTag("plan.approve"), enabled = !actions.busy,
        )
        else -> {}
    }
}

private fun prompt(thread: WorkThread, topic: ThreadTopic): String = when (topic) {
    is ThreadTopic.Item -> topic.item.replyPrompt
    ThreadTopic.Plan -> "Tell the Bot what to change"
    ThreadTopic.Rest -> "Write about this Thread"
    else -> "Message ${thread.titleOf(topic)}"
}
