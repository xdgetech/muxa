package tech.xdge.muxa.app.next

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.SwipeToDismissBox
import androidx.compose.material3.SwipeToDismissBoxValue
import androidx.compose.material3.Text
import androidx.compose.material3.rememberSwipeToDismissBoxState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.launch
import tech.xdge.muxa.app.ui.Icons
import tech.xdge.muxa.app.ui.LocalPhoneLayout
import tech.xdge.muxa.app.ui.Palette
import tech.xdge.muxa.app.ui.Theme
import tech.xdge.muxa.v2.Inbox
import tech.xdge.muxa.v2.InboxItem
import tech.xdge.muxa.v2.ItemKind
import tech.xdge.muxa.v2.V2Request

/** What the Inbox list shows. */
data class InboxFilter(
    val kind: ItemKind? = null,
    val workspace: String? = null,
    /** Null: every category (ADR 0118). */
    val category: CategoryScope? = null,
    val showDone: Boolean = false,
) {
    val narrows: Boolean get() = kind != null || workspace != null || category != null

    /** The menu's own filters; the category shows on its bar. */
    val menuIsOn: Boolean get() = kind != null || workspace != null || showDone

    /** `Inbox · News` while a category is picked. */
    val title: String get() = category?.let { "Inbox · ${scopeTitle(it)}" } ?: "Inbox"

    fun shows(item: InboxItem) =
        (kind == null || item.kind == kind) && (workspace == null || item.workspace == workspace) && category?.has(item) != false

    /** What an empty list says. */
    fun emptyText(inboxEmpty: Boolean): String = when {
        inboxEmpty -> "Nothing to do."
        category != null && kind == null && workspace == null -> "Nothing in ${scopeTitle(category)}."
        else -> "Nothing matches the filter."
    }

    /** The item to show after the filter changed: [id] while it still shows, else the first item that does. */
    fun selection(id: String?, inbox: Inbox): String? {
        val shown = inbox.items.filter(::shows) + if (showDone) inbox.done.filter(::shows) else emptyList()
        return id?.takeIf { keep -> shown.any { it.id == keep } } ?: shown.firstOrNull()?.id
    }
}

/** Filter (kind, Workspace, Done), Reorder and More, as icons beside the Inbox's title. The category is on [InboxCategoryBar]. */
@Composable
fun InboxTools(
    model: NextModel,
    filter: InboxFilter,
    change: (InboxFilter) -> Unit,
    reordering: Boolean,
    reorder: (Boolean) -> Unit,
) {
    var menu by remember { mutableStateOf(false) }
    val workspaces = model.inbox.items.mapNotNull { it.workspace }.toSortedSet()
    Box {
        IconButton({ menu = true }, Modifier.testTag("inbox.filter")) {
            Icon(Icons.filter, if (filter.menuIsOn) "Filter, on" else "Filter", tint = if (filter.menuIsOn) Palette.accent else Palette.textSecondary)
        }
        DropdownMenu(menu, { menu = false }) {
            fun pick(f: InboxFilter) {
                menu = false
                change(f)
            }
            DropdownMenuItem({ Text("Every kind") }, { pick(filter.copy(kind = null)) })
            for (k in ItemKind.entries) DropdownMenuItem({ Text(k.title) }, { pick(filter.copy(kind = k)) })
            HorizontalDivider()
            DropdownMenuItem({ Text("Every Workspace") }, { pick(filter.copy(workspace = null)) })
            for (w in workspaces) DropdownMenuItem({ Text(w) }, { pick(filter.copy(workspace = w)) })
            HorizontalDivider()
            DropdownMenuItem({ Text(if (filter.showDone) "Hide Done" else "Show Done") }, {
                pick(filter.copy(showDone = !filter.showDone))
            })
        }
    }
    // Moving items means little in a narrowed list.
    if (!filter.narrows) {
        IconButton({ reorder(!reordering) }, Modifier.testTag("inbox.reorder")) {
            Icon(Icons.reorder, if (reordering) "Done Reordering" else "Reorder", tint = if (reordering) Palette.accent else Palette.textSecondary)
        }
    }
    InboxMoreMenu(model, filter.category)
}

@Composable
fun InboxList(
    model: NextModel,
    visible: List<InboxItem>,
    filter: InboxFilter,
    selected: String?,
    reordering: Boolean,
    /** Get started (ADR 0111), above the items while the host is new. */
    getStarted: (@Composable () -> Unit)? = null,
    select: (String) -> Unit,
) {
    val list = rememberLazyListState()
    // A new item goes on top. The list keeps its first row in place on an insert,
    // which would hide the new item above it.
    LaunchedEffect(visible.firstOrNull()?.id) {
        if (list.firstVisibleItemIndex <= 1) list.scrollToItem(0)
    }
    LazyColumn(
        Modifier.fillMaxWidth().testTag("inbox.list"),
        state = list,
        contentPadding = PaddingValues(horizontal = 12.dp, vertical = 6.dp),
        verticalArrangement = Arrangement.spacedBy(if (LocalPhoneLayout.current) 6.dp else 4.dp),
    ) {
        getStarted?.let { card -> item(key = "getstarted") { card() } }
        items(visible, key = { it.id }) { item ->
            val at = model.inbox.items.indexOfFirst { it.id == item.id }
            val live = model.isLive(item.id)
            Row(verticalAlignment = Alignment.CenterVertically) {
                val row = @Composable { InboxRow(model, item, item.id == selected, live) { select(item.id) } }
                // A host not connected keeps its rows read-only (ADR 0109 §8).
                if (live) SwipeRow(model, item, Modifier.weight(1f)) { row() } else Box(Modifier.weight(1f)) { row() }
                if (reordering && !filter.narrows && live) {
                    IconButton({ model.inbox(V2Request.InboxMove(item.id, at - 1)) }, enabled = at > 0) {
                        Icon(Icons.moveUp, "Move Up")
                    }
                    IconButton({ model.inbox(V2Request.InboxMove(item.id, at + 1)) }, enabled = at < model.inbox.items.size - 1) {
                        Icon(Icons.moveDown, "Move Down")
                    }
                }
            }
        }
        if (visible.isEmpty() && getStarted == null) {
            item {
                Text(
                    filter.emptyText(model.inbox.items.isEmpty()),
                    Modifier.padding(16.dp), color = Palette.textSecondary,
                )
            }
        }
        val done = model.inbox.done.filter(filter::shows)
        if (filter.showDone && done.isNotEmpty()) {
            item { SectionHeader("Done", Palette.textTertiary, done.size) }
            items(done, key = { "done-" + it.id }) { item ->
                InboxRow(model, item, item.id == selected, model.isLive(item.id)) { select(item.id) }
            }
        }
    }
}

/** A list section's header: small capitals in the section's color, and a count. */
@Composable
fun SectionHeader(title: String, color: Color, count: Int? = null) {
    Row(Modifier.padding(start = 6.dp, end = 6.dp, top = 10.dp, bottom = 4.dp), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
        Text(title.uppercase(), color = color, fontSize = 11.5.sp, fontWeight = FontWeight.SemiBold, letterSpacing = 0.7.sp)
        count?.let { Text("$it", color = Palette.textTertiary, fontSize = 11.5.sp, fontWeight = FontWeight.SemiBold) }
    }
}

/** An item's row; a long press offers Protect or Unprotect while its host is connected (ADR 0118). */
@Composable
private fun InboxRow(model: NextModel, item: InboxItem, selected: Boolean, live: Boolean, select: () -> Unit) {
    var menu by remember { mutableStateOf(false) }
    Box {
        ItemRow(
            item, selected = selected, mark = model.markOf(item.id), live = live,
            onLongClick = if (live) ({ menu = true }) else null, onClick = select,
        )
        DropdownMenu(menu, { menu = false }) {
            val on = item.protected != null
            DropdownMenuItem(
                { Text(if (on) "Unprotect" else "Protect") },
                {
                    menu = false
                    model.inbox(if (on) V2Request.InboxUnprotect(item.id) else V2Request.InboxProtect(item.id))
                },
                Modifier.testTag(if (on) "row.unprotect" else "row.protect"),
                leadingIcon = { Icon(if (on) Icons.unprotect else Icons.protect, null) },
            )
        }
    }
}

/** Swipe left for Done, right for Later. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun SwipeRow(model: NextModel, item: InboxItem, modifier: Modifier, content: @Composable () -> Unit) {
    val state = rememberSwipeToDismissBoxState()
    val scope = rememberCoroutineScope()
    SwipeToDismissBox(
        state,
        modifier = modifier.clip(RoundedCornerShape(14.dp)),
        onDismiss = { value ->
            when (value) {
                SwipeToDismissBoxValue.EndToStart -> model.inbox(V2Request.InboxDone(item.id))
                SwipeToDismissBoxValue.StartToEnd -> model.inbox(V2Request.InboxLater(item.id))
                SwipeToDismissBoxValue.Settled -> {}
            }
            // The row leaves when the Inbox changes; until then it stays in place.
            scope.launch { state.reset() }
        },
        backgroundContent = {
            val later = state.dismissDirection == SwipeToDismissBoxValue.StartToEnd
            Row(
                Modifier.fillMaxSize().background(if (later) Theme.later else Theme.done).padding(horizontal = 20.dp),
                horizontalArrangement = if (later) Arrangement.Start else Arrangement.End,
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Icon(if (later) Icons.later else Icons.check, null, tint = Color.White)
                Spacer(Modifier.width(8.dp))
                Text(if (later) "Later" else "Done", color = Color.White, fontWeight = FontWeight.SemiBold, fontSize = 13.sp)
            }
        },
    ) { content() }
}
