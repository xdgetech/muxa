package tech.xdge.muxa.app.next

import android.content.ClipData
import android.content.ClipboardManager
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.produceState
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import java.time.Instant
import java.time.LocalDate
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.time.format.FormatStyle
import java.time.format.TextStyle
import java.time.temporal.ChronoUnit
import java.util.Locale
import kotlinx.coroutines.delay
import tech.xdge.muxa.app.ui.Icons
import tech.xdge.muxa.app.ui.KindColors
import tech.xdge.muxa.app.ui.KindPalette
import tech.xdge.muxa.app.ui.LocalPhoneLayout
import tech.xdge.muxa.app.ui.Palette
import tech.xdge.muxa.app.ui.SecondaryButton
import tech.xdge.muxa.app.ui.Theme
import tech.xdge.muxa.v2.InboxItem
import tech.xdge.muxa.v2.ItemKind
import tech.xdge.muxa.v2.Terminal
import tech.xdge.muxa.v2.V2Request

val ItemKind.title: String
    get() = when (this) {
        ItemKind.REVIEW -> "Review"
        ItemKind.REPLY -> "Reply"
        ItemKind.DECIDE -> "Decide"
        ItemKind.READ -> "Read"
        ItemKind.TODO -> "To do"
        ItemKind.FAILED -> "Failed"
    }

/** The kind's chip colors, as the design's `K`. To do is neutral. */
val ItemKind.colors: KindColors
    get() = when (this) {
        ItemKind.REVIEW -> KindPalette.review
        ItemKind.FAILED -> KindPalette.failed
        ItemKind.REPLY -> KindPalette.reply
        ItemKind.DECIDE -> KindPalette.decide
        ItemKind.READ -> KindPalette.read
        ItemKind.TODO -> KindPalette.todo
    }

val ItemKind.tint: Color get() = colors.content

/** The action Ctrl+Enter takes on an item of this kind. */
val ItemKind.mainAction: String
    get() = when (this) {
        ItemKind.REVIEW -> "Approve"
        ItemKind.FAILED -> "Retry"
        else -> "Done"
    }

@Composable
fun KindLabel(kind: ItemKind) {
    Text(kind.title, style = MaterialTheme.typography.labelMedium, fontWeight = FontWeight.SemiBold, color = kind.tint)
}

/** A due date: "today", a weekday this week, or the date; red once it has passed. */
@Composable
fun DueLabel(due: String) {
    val today = NextModel.today()
    val overdue = due < today
    Text(
        dueText(due, today),
        fontSize = 12.5.sp,
        color = if (overdue) Theme.failure else Palette.textSecondary,
        maxLines = 1,
        modifier = Modifier.semantics { contentDescription = if (overdue) "Overdue $due" else "Due $due" },
    )
}

/** [due] and [today] are `YYYY-MM-DD`. */
fun dueText(due: String, today: String): String {
    if (due == today) return "today"
    val (d, t) = runCatching { LocalDate.parse(due) to LocalDate.parse(today) }.getOrNull() ?: return due
    val days = ChronoUnit.DAYS.between(t, d)
    return when {
        days in 1..WEEK_DAYS -> d.dayOfWeek.getDisplayName(TextStyle.SHORT, Locale.getDefault())
        d.year == t.year -> d.format(DateTimeFormatter.ofPattern("MMM d", Locale.getDefault()))
        else -> due
    }
}

/**
 * How long ago an item was created, as one short token: `now`, `5m`, `3h`,
 * `yesterday`, `Nov 24`. [created] and [now] are Unix seconds; a host clock
 * ahead of the device's reads as now.
 */
fun ageText(created: Long, now: Long, zone: ZoneId = ZoneId.systemDefault(), locale: Locale = Locale.getDefault()): String {
    val seconds = maxOf(0L, now - created)
    if (seconds < MINUTE_SECONDS) return "now"
    if (seconds < HOUR_SECONDS) return "${seconds / MINUTE_SECONDS}m"
    if (seconds < DAY_SECONDS) return "${seconds / HOUR_SECONDS}h"
    val date = Instant.ofEpochSecond(created).atZone(zone).toLocalDate()
    val today = Instant.ofEpochSecond(now).atZone(zone).toLocalDate()
    return when {
        date == today.minusDays(1) -> "yesterday"
        date.year == today.year -> date.format(DateTimeFormatter.ofPattern("MMM d", locale))
        else -> date.format(DateTimeFormatter.ofLocalizedDate(FormatStyle.MEDIUM).withLocale(locale))
    }
}

/** The date and time an item was created, for its detail. */
fun createdText(created: Long, zone: ZoneId = ZoneId.systemDefault(), locale: Locale = Locale.getDefault()): String =
    DateTimeFormatter.ofLocalizedDateTime(FormatStyle.MEDIUM, FormatStyle.SHORT).withLocale(locale)
        .format(Instant.ofEpochSecond(created).atZone(zone))

/** The time now in Unix seconds, read again each minute. */
@Composable
fun minuteClock(): Long {
    val now by produceState(System.currentTimeMillis() / 1000) {
        while (true) {
            delay(MINUTE_SECONDS * 1000)
            value = System.currentTimeMillis() / 1000
        }
    }
    return now
}

/** An item's age, as [ageText] puts it; it updates each minute. */
@Composable
fun ItemAge(created: Long, modifier: Modifier = Modifier) {
    Text(
        ageText(created, minuteClock()), modifier.semantics { contentDescription = "Created ${createdText(created)}" },
        fontSize = 12.5.sp, color = Palette.textSecondary, maxLines = 1,
    )
}

/** Where an item came from: its Workspace, and the Routine, Task or capture. */
fun whereFrom(item: InboxItem): String = listOfNotNull(
    item.workspace,
    item.routine?.let { "Routine · ${it.name}" } ?: when (item.source) {
        "task" -> "Task"
        "routine" -> "Routine"
        else -> "captured"
    },
).joinToString(" · ")

/** An Inbox item as the design's card: the kind's chip, the title, where it came from, its age and when it is due. */
@Composable
fun ItemRow(
    item: InboxItem,
    modifier: Modifier = Modifier,
    selected: Boolean = false,
    /** The item's host, with several hosts (ADR 0109 §5). */
    mark: String? = null,
    /** False while its host is not connected: the row is dimmed (ADR 0109 §8). */
    live: Boolean = true,
    onLongClick: (() -> Unit)? = null,
    onClick: (() -> Unit)? = null,
) {
    val clickable = when {
        onLongClick != null -> Modifier.combinedClickable(onLongClick = onLongClick, onClick = onClick ?: {})
        onClick != null -> Modifier.clickable(onClick = onClick)
        else -> Modifier
    }
    // The tablet's sidebar is denser, as the design's rows there.
    val compact = !LocalPhoneLayout.current
    Row(
        modifier
            .alpha(if (live) 1f else OFFLINE_ALPHA)
            .fillMaxWidth()
            .clip(CARD)
            .background(if (selected) Palette.picked else Palette.raised)
            .semantics { this.selected = selected }
            .then(clickable)
            .padding(if (compact) 10.dp else 12.dp)
            .testTag("item.${item.id}"),
        horizontalArrangement = Arrangement.spacedBy(if (compact) 10.dp else 12.dp),
    ) {
        // The kind says how to answer; under it, a Routine item's category.
        Column(
            Modifier.width(56.dp).padding(top = 1.dp),
            verticalArrangement = Arrangement.spacedBy(4.dp),
        ) {
            KindChip(item.kind, Modifier.fillMaxWidth(), item.waiting)
            item.category?.let { CategoryChip(it, Modifier.fillMaxWidth().testTag("item.${item.id}.category")) }
        }
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(if (compact) 2.dp else 3.dp)) {
            Text(
                item.title, fontSize = if (compact) 14.sp else 15.sp, lineHeight = if (compact) 19.sp else 20.sp,
                maxLines = 2, overflow = TextOverflow.Ellipsis,
            )
            Row(horizontalArrangement = Arrangement.spacedBy(6.dp), verticalAlignment = Alignment.CenterVertically) {
                Text(whereFrom(item), Modifier.weight(1f, fill = false), fontSize = 12.5.sp, color = Palette.textSecondary,
                    maxLines = 1, overflow = TextOverflow.Ellipsis)
                mark?.let { HostMark(it, Modifier.testTag("item.${item.id}.host")) }
                Text("·", fontSize = 12.5.sp, color = Palette.textSecondary)
                ItemAge(item.created, Modifier.testTag("item.${item.id}.age"))
                Spacer(Modifier.weight(1f))
                item.bot?.let { BotChip(it, Modifier.testTag("item.${item.id}.bot")) }
                if (item.protected != null) {
                    Icon(Icons.protect, "Protected", Modifier.size(14.dp).testTag("item.${item.id}.protected"), tint = Palette.textSecondary)
                }
                item.due?.let { DueLabel(it) }
            }
        }
    }
}

/**
 * The wide pane: what the item asks, and its actions. [position] is where the
 * item stands in the user's order, from 1; null when done.
 */
@Composable
fun InboxItemPane(
    model: NextModel,
    item: InboxItem,
    position: Int?,
    actions: ItemActionState,
    openTerminal: (Terminal) -> Unit,
    newTask: (TaskSeed) -> Unit,
    onDone: () -> Unit,
) {
    Column(
        Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(horizontal = 24.dp, vertical = 20.dp).widthIn(max = 760.dp),
        verticalArrangement = Arrangement.spacedBy(16.dp),
    ) {
        Row(horizontalArrangement = Arrangement.spacedBy(10.dp), verticalAlignment = Alignment.CenterVertically) {
            KindChip(item.kind, Modifier.width(56.dp), item.waiting)
            item.category?.let { CategoryChip(it, Modifier.testTag("detail.category")) }
            val meta = listOfNotNull(position?.let { "#$it" }, source(item), item.workspace).joinToString(" · ")
            Text(meta, Modifier.weight(1f, fill = false), fontSize = 13.sp, color = Palette.textSecondary, maxLines = 1)
            item.bot?.let { BotChip(it, Modifier.testTag("detail.bot")) }
            item.due?.let { DueLabel(it) }
        }
        SelectionContainer {
            Text(item.title, fontSize = 22.sp, lineHeight = 28.sp, fontWeight = FontWeight.SemiBold, modifier = Modifier.testTag("detail.title"))
        }
        Text("Created ${createdText(item.created)}", Modifier.testTag("detail.created"), fontSize = 13.sp, color = Palette.textSecondary)
        if (item.protected != null) ProtectedNote()
        // The plan below says it with its steps.
        item.note?.takeIf { model.planToAnswer(item) == null }?.let { note ->
            Column(
                Modifier.fillMaxWidth().background(Palette.surface, RoundedCornerShape(10.dp))
                    .border(1.dp, Palette.border, RoundedCornerShape(10.dp)).padding(14.dp),
                verticalArrangement = Arrangement.spacedBy(6.dp),
            ) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Text("Summary", Modifier.weight(1f), fontSize = 12.sp, color = Palette.textTertiary)
                    CopyNoteButton(note)
                }
                MarkdownText(note, Modifier.testTag("detail.note"))
            }
        }
        if (position != null && item.waiting) ItemWaiting(model, item, openTerminal, onDone)
        ItemPlan(model, item)
        ItemFiles(model, item)
        ItemOffers(model, item, position != null, actions, openTerminal, newTask, onDone)
        if (position == null) {
            SecondaryButton("Reopen", { model.inbox(V2Request.InboxReopen(item.id)) })
        } else {
            ItemActions(model, item, actions, openTerminal, newTask, onDone = onDone)
        }
        model.requestError?.let { Text(it, Modifier.testTag("detail.error"), color = Theme.failure) }
    }
}

/** What a Bot or the Capture assistant put on the item: links and proposals. [open] is false for a done item. */
@Composable
fun ItemOffers(
    model: NextModel,
    item: InboxItem,
    open: Boolean,
    actions: ItemActionState,
    openTerminal: (Terminal) -> Unit,
    newTask: (TaskSeed) -> Unit,
    onDone: () -> Unit,
) {
    if (item.links.isNotEmpty()) ItemLinks(item.links)
    item.proposal?.let { ProposalBox(it) }
    item.settingsProposal?.let { p -> SettingsProposalBox(p, open, actions.busy) { actions.apply(item, onDone) } }
    item.suggestion?.takeIf { open }?.let { s ->
        SuggestionBox(
            s,
            answer = { accept ->
                model.inbox(V2Request.InboxSuggestion(item.id, accept))
                // A split ends the item; its parts take its place.
                if (accept && s.split.isNotEmpty()) onDone()
            },
            startTask = s.taskGoal?.let { goal -> { newTask(TaskSeed(item.title, s.workspace ?: item.workspace, goal, model.hostOf(item.id)?.key)) } },
            ask = s.bot?.takeIf { TaskDraft.ask(item, it) != null }?.let { bot -> { actions.ask(item, bot, openTerminal) } },
        )
    }
}

/** A protected item: what Protect keeps it from, and what it does not (ADR 0118). */
@Composable
private fun ProtectedNote() {
    Row(Modifier.testTag("detail.protected"), horizontalArrangement = Arrangement.spacedBy(6.dp), verticalAlignment = Alignment.CenterVertically) {
        Icon(Icons.protect, null, Modifier.size(14.dp), tint = Palette.textSecondary)
        Text(PROTECT_HELP, fontSize = 13.sp, color = Palette.textSecondary)
    }
}

/** Copies the whole note as written; the note itself selects any part. */
@Composable
private fun CopyNoteButton(note: String) {
    val context = LocalContext.current
    IconButton(
        { context.getSystemService(ClipboardManager::class.java)?.setPrimaryClip(ClipData.newPlainText("muxa note", note)) },
        Modifier.size(32.dp).testTag("detail.note.copy"),
    ) {
        Icon(Icons.copy, "Copy note", Modifier.size(18.dp), tint = Palette.textSecondary)
    }
}

private fun source(item: InboxItem) = when (item.source) {
    "task" -> "From a Task"
    "routine" -> "From a Routine"
    "v1" -> "From the old muxa"
    else -> "Captured"
}

const val PROTECT_HELP = "Protected. Delete Older skips protected items. A done item still leaves after 100 newer done items."

private val CARD = RoundedCornerShape(14.dp)
private const val OFFLINE_ALPHA = 0.55f
private const val WEEK_DAYS = 6L
private const val MINUTE_SECONDS = 60L
private const val HOUR_SECONDS = 3_600L
private const val DAY_SECONDS = 86_400L
