package tech.xdge.muxa.app.next

import android.view.KeyEvent
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.input.TextFieldLineLimits
import androidx.compose.foundation.text.input.TextFieldState
import androidx.compose.foundation.text.input.setTextAndPlaceCursorAtEnd
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshotFlow
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.input.key.KeyEventType
import androidx.compose.ui.input.key.isAltPressed
import androidx.compose.ui.input.key.isCtrlPressed
import androidx.compose.ui.input.key.isMetaPressed
import androidx.compose.ui.input.key.isShiftPressed
import androidx.compose.ui.input.key.key
import androidx.compose.ui.input.key.onPreviewKeyEvent
import androidx.compose.ui.input.key.type
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.launch
import tech.xdge.muxa.app.ui.LinkButton
import tech.xdge.muxa.app.ui.MonoFont
import tech.xdge.muxa.app.ui.Palette
import tech.xdge.muxa.app.ui.PrimaryButton
import tech.xdge.muxa.app.ui.SecondaryButton
import tech.xdge.muxa.app.ui.StateColors
import tech.xdge.muxa.app.ui.Theme
import tech.xdge.muxa.app.ui.Tone
import tech.xdge.muxa.v2.ChatEntry
import tech.xdge.muxa.v2.ChatOption
import tech.xdge.muxa.v2.ChatPrompt
import tech.xdge.muxa.v2.Terminal

/**
 * The conversation of a Task's agent from its own records (plan F4), followed
 * while Focus shows the Task: Chat shows it, and the Needs-you bar shows the
 * choice it waits on in every view.
 */
class ChatLink(private val model: NextModel) {
    var number by mutableStateOf<Int?>(null)
    var attempt by mutableIntStateOf(0)
        private set
    val ended: String? get() = number?.let { model.chatEnded[it] }
    val entries: List<ChatEntry>? get() = number?.let { model.chats[it] }
    val prompt: ChatPrompt? get() = number?.let { model.chatPrompts[it] }

    fun reopen() {
        number?.let(model::closeChat)
        number = null
        attempt += 1
    }
}

/** Follows [terminal]'s conversation while shown; null for a terminal without one. */
@Composable
fun rememberChat(model: NextModel, terminal: Terminal): ChatLink? {
    val link = remember(terminal.id) { ChatLink(model) }
    val follows = terminal.isTaskAgent
    LaunchedEffect(terminal.id, link.attempt, follows) { if (follows) link.number = model.openChatWhenReady(terminal.id) }
    DisposableEffect(terminal.id) { onDispose { link.number?.let(model::closeChat) } }
    return link.takeIf { follows }
}

/** Chat: the conversation. Answers go to the terminal as input; muxa never answers a menu by itself. */
@Composable
fun ChatView(link: ChatLink, modifier: Modifier) {
    val ended = link.ended
    val entries = link.entries
    Column(modifier.testTag("focus.chatpanel")) {
        when {
            ended != null -> Column(
                Modifier.fillMaxSize().padding(16.dp),
                verticalArrangement = Arrangement.Center,
                horizontalAlignment = Alignment.CenterHorizontally,
            ) {
                Text(ended, color = Palette.textSecondary)
                LinkButton("Open again", link::reopen)
            }
            entries != null -> Conversation(entries, Modifier.fillMaxSize())
            else -> Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) { CircularProgressIndicator() }
        }
    }
}

@Composable
private fun Conversation(entries: List<ChatEntry>, modifier: Modifier) {
    val list = rememberLazyListState()
    // Follows the end until the user scrolls away from it, and again once they come
    // back. Rows grow after their first layout (Markdown), so one scroll on open is
    // not enough: each time more content appears below, it scrolls again.
    var follow by remember { mutableStateOf(true) }
    LaunchedEffect(list) {
        snapshotFlow { list.isScrollInProgress }.collect { scrolling ->
            if (!scrolling) follow = !list.canScrollForward
        }
    }
    LaunchedEffect(list) {
        snapshotFlow { list.canScrollForward to list.layoutInfo.totalItemsCount }.collect { (more, count) ->
            if (more && follow && count > 0 && !list.isScrollInProgress) list.scrollToItem(count - 1, END_OFFSET)
        }
    }
    LazyColumn(modifier.testTag("chat.list"), state = list, contentPadding = PaddingValues(vertical = 8.dp)) {
        items(entries, key = { it.id }) { ChatRow(it) }
    }
}

@Composable
private fun ChatRow(e: ChatEntry) {
    val pad = Modifier.fillMaxWidth().padding(horizontal = 14.dp, vertical = 6.dp)
    when (e.kind) {
        "user" -> Box(pad, contentAlignment = Alignment.CenterEnd) {
            Text(
                e.text.orEmpty(),
                Modifier
                    .widthIn(max = 520.dp)
                    .background(Theme.userBubble, RoundedCornerShape(14.dp))
                    .padding(horizontal = 12.dp, vertical = 8.dp)
                    .testTag("chat.user"),
            )
        }
        "tool" -> Column(
            pad.background(Theme.toolCard, RoundedCornerShape(10.dp)).border(1.dp, Palette.border, RoundedCornerShape(10.dp))
                .padding(10.dp).testTag("chat.tool"),
        ) {
            Text("${e.tool?.name ?: "Tool"} ${e.tool?.summary.orEmpty()}", fontSize = 12.5.sp, color = Palette.text,
                fontFamily = MonoFont.family, maxLines = 2, overflow = TextOverflow.Ellipsis)
            e.tool?.result?.let {
                Text(it, fontSize = 11.5.sp, fontFamily = MonoFont.family, maxLines = 4,
                    color = if (e.tool?.error == true) Theme.failure else Palette.textSecondary)
            }
        }
        "notice" -> Text(e.text.orEmpty(), pad, fontSize = 12.sp, color = Palette.textTertiary)
        else -> MarkdownText(e.text.orEmpty(), pad.testTag("chat.assistant"))
    }
}

/**
 * The choice the agent waits on, as the amber Needs-you bar. Each option sends
 * the input the adapter checked (ADR 0009); the first is the filled one. A
 * prompt without options, or none while the agent waits ([p] null), is answered
 * in the terminal: [openTerminal] shows it. [expanded] shows the whole question
 * and every option; otherwise the first lines and only short options, so the
 * terminal keeps its room.
 */
@Composable
fun NeedsYouBar(
    p: ChatPrompt?,
    pick: (String) -> Unit,
    modifier: Modifier = Modifier,
    expanded: Boolean = true,
    openTerminal: (() -> Unit)? = null,
) {
    val title = when (p?.kind) {
        null -> "the agent waits in the terminal"
        "permission" -> "the agent asks to go on"
        "question" -> "the agent asks"
        "plan" -> "the agent asks to leave plan mode"
        else -> "the agent waits"
    }
    val options = p?.options.orEmpty()
    Column(
        modifier
            .fillMaxWidth()
            .background(StateColors.needsYouBackground, RoundedCornerShape(12.dp))
            .border(1.dp, StateColors.needsYouBorder, RoundedCornerShape(12.dp))
            .padding(horizontal = 12.dp, vertical = 8.dp)
            .testTag("chat.prompt"),
        verticalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
            Dot(StateColors.needsYou)
            Text("Needs you: $title", fontSize = 14.sp, lineHeight = 18.sp, fontWeight = FontWeight.SemiBold)
        }
        p?.question?.let { q ->
            if (expanded) {
                Box(Modifier.heightIn(max = MAX_QUESTION.dp).verticalScroll(rememberScrollState()).testTag("chat.prompt.question")) {
                    MarkdownText(q, fontSize = 14.sp)
                }
            } else {
                val plain = q.replace("**", "").lines().filter { it.isNotBlank() }.joinToString(" ")
                Text(plain, fontSize = 14.sp, lineHeight = 18.sp, maxLines = 2, overflow = TextOverflow.Ellipsis)
            }
        }
        if (options.isEmpty()) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                Text("Answer it in the Terminal.", Modifier.weight(1f), fontSize = 13.sp, color = Palette.textSecondary)
                openTerminal?.let {
                    PrimaryButton("Open Terminal", it, Modifier.testTag("chat.prompt.terminal"), tone = Tone.NEEDS_YOU)
                }
            }
        } else if (options.all { it.label.length <= SHORT_LABEL } && options.size <= 2) {
            FlowRow(horizontalArrangement = Arrangement.spacedBy(6.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                options.forEachIndexed { i, o -> OptionButton(i, o, pick, Modifier) }
            }
        } else if (!expanded) {
            // Long options would push the terminal off a phone's screen.
            Text("Answer it in the terminal below, or in Chat.", fontSize = 13.sp, color = Palette.textSecondary)
        } else {
            options.forEachIndexed { i, o -> OptionButton(i, o, pick, Modifier.fillMaxWidth(), maxLines = 4) }
        }
    }
}

@Composable
private fun OptionButton(i: Int, o: ChatOption, pick: (String) -> Unit, modifier: Modifier, maxLines: Int = 1) {
    val tag = modifier.testTag("chat.option.${o.label}")
    if (i == 0 && o.cancel != true) {
        PrimaryButton(o.label, { pick(o.input) }, tag, tone = Tone.NEEDS_YOU, maxLines = maxLines)
    } else {
        SecondaryButton(o.label, { pick(o.input) }, tag, maxLines = maxLines)
    }
}

/** Past any row's height: a scroll to the last row with it lands at the list's end. */
private const val END_OFFSET = 1_000_000

/** A longer question scrolls inside the bar, so the options and the field stay on screen. */
private const val MAX_QUESTION = 180
/** Options this short sit side by side on a phone. */
private const val SHORT_LABEL = 14

/**
 * A Task's multiline message field. The Send button submits the draft.
 * [round] is the phone's pill shape. [takesFocus] gives it the keyboard each time it turns true.
 */
@Composable
fun Composer(
    model: NextModel,
    terminal: Terminal,
    draft: String,
    onDraftChange: (String) -> Unit,
    /** The caller keeps them with the draft, so both outlive a look at the terminal. */
    images: ComposerImages,
    round: Boolean,
    modifier: Modifier = Modifier,
    takesFocus: Boolean = false,
) {
    val focus = remember { FocusRequester() }
    LaunchedEffect(terminal.id, takesFocus) { if (takesFocus) focus.requestFocus() }
    fun send(text: String) {
        if (images.picked.isEmpty()) {
            onDraftChange("")
            return model.sendMessage(text, terminal)
        }
        // The text stays until the message went: an upload takes time and can fail. The host sends
        // it, so the text and the paths are one message.
        model.scope.launch {
            if (images.send(text, ImageRecipient.Task(terminal.id), model) { message, _ -> model.tellTask(message, terminal.id) }) onDraftChange("")
        }
    }
    MessageField(
        draft, onDraftChange, if (terminal.isTaskAgent) "Reply, or tell it what to change" else "Type into the terminal",
        round, ::send, images, modifier, focus, refusal = { "Only a Task's agent takes a file.".takeUnless { terminal.isTaskAgent } },
    )
}

/**
 * A multiline message field with its Send button. A hardware keyboard's Enter sends too, and its
 * Shift+Enter adds a line. The on-screen keyboard's Enter adds a line: it has no Shift+Enter.
 * [send] gets the text, which is empty when only [images] go.
 */
@Composable
fun MessageField(
    draft: String,
    onDraftChange: (String) -> Unit,
    placeholder: String,
    round: Boolean,
    send: (String) -> Unit,
    images: ComposerImages,
    modifier: Modifier = Modifier,
    focus: FocusRequester = remember { FocusRequester() },
    enabled: Boolean = true,
    /** The part of the screen the test tags name. */
    tag: String = "chat",
    description: String = "Reply",
    /** False when another button sends the text. */
    sendsBeside: Boolean = true,
    /** Leaves out Send while there is nothing to send, so a narrow column has room for [placeholder]. */
    compact: Boolean = false,
    /** Why files with these names cannot go; null when they can. */
    refusal: (List<String>) -> String? = { null },
) {
    val shape = RoundedCornerShape(if (round) 24.dp else 10.dp)
    val state = remember { TextFieldState(draft) }
    // The last text the caller and the field agreed on: a draft that differs is the caller's change.
    var agreed by remember { mutableStateOf(draft) }
    fun report() {
        val now = state.text.toString()
        if (now == agreed) return
        agreed = now
        onDraftChange(now)
    }
    LaunchedEffect(draft, agreed) {
        if (draft != agreed) {
            agreed = draft
            state.setTextAndPlaceCursorAtEnd(draft)
        }
    }
    val latest by rememberUpdatedState(::report)
    LaunchedEffect(state) { snapshotFlow { state.text.toString() }.collect { latest() } }
    val canSend = enabled && !images.busy && (state.text.isNotBlank() || images.picked.isNotEmpty())
    val submit = {
        report()
        send(state.text.trim().toString())
    }
    Column(modifier, verticalArrangement = Arrangement.spacedBy(6.dp)) {
        ImageStrip(images)
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            if (refusal(listOf("a.png")) == null) ImageButton(images, refusal)
            BasicTextField(
                state,
                Modifier.weight(1f).receivesImages(images, refusal).focusRequester(focus).hardwareEnterSends(canSend, submit)
                    .testTag("$tag.field").semantics { contentDescription = description },
                readOnly = images.sending,
                textStyle = TextStyle(color = Palette.text, fontSize = 15.sp),
                cursorBrush = SolidColor(Palette.accent),
                lineLimits = TextFieldLineLimits.MultiLine(maxHeightInLines = 8),
                decorator = { field ->
                    Box(
                        Modifier.heightIn(min = 48.dp).background(Palette.ground, shape).border(1.dp, Palette.borderStrong, shape)
                            .padding(horizontal = if (compact) 12.dp else 16.dp),
                        contentAlignment = Alignment.CenterStart,
                    ) {
                        if (state.text.isEmpty()) {
                            Text(
                                placeholder,
                                color = Palette.textTertiary, fontSize = 15.sp, maxLines = 1,
                            )
                        }
                        field()
                    }
                },
            )
            val nothing = state.text.isBlank() && images.picked.isEmpty()
            if (sendsBeside && !(compact && nothing)) SendButton("Send", canSend, submit, Modifier.testTag("$tag.send"))
        }
    }
}

/** The input method gets a key first, so the Enter that confirms a conversion does not come here. */
private fun Modifier.hardwareEnterSends(canSend: Boolean, send: () -> Unit) = onPreviewKeyEvent { e ->
    val enter = e.key == Key.Enter || e.key == Key.NumPadEnter
    val modified = e.isShiftPressed || e.isAltPressed || e.isCtrlPressed || e.isMetaPressed
    val onScreen = e.nativeKeyEvent.flags and KeyEvent.FLAG_SOFT_KEYBOARD != 0
    if (!enter || modified || onScreen) return@onPreviewKeyEvent false
    // A held key sends once.
    if (e.type == KeyEventType.KeyDown && e.nativeKeyEvent.repeatCount == 0 && canSend) send()
    true
}

@Composable
fun TaskRequestError(model: NextModel) {
    model.requestError?.let { Text(it, Modifier.padding(horizontal = 12.dp, vertical = 4.dp), color = Theme.failure, fontSize = 12.5.sp) }
}
