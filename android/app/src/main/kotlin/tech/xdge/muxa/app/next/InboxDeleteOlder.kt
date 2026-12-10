package tech.xdge.muxa.app.next

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.FilterChip
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.unit.dp
import tech.xdge.muxa.app.ui.DestructiveButton
import tech.xdge.muxa.app.ui.Icons
import tech.xdge.muxa.app.ui.LinkButton
import tech.xdge.muxa.app.ui.Palette
import tech.xdge.muxa.app.ui.PrimaryButton
import tech.xdge.muxa.v2.Inbox
import tech.xdge.muxa.v2.V2Request

/** The ages "Delete older than…" offers, in days (ADR 0116). */
val DELETE_OLDER_DAYS = listOf(1, 3, 5, 7, 30)

private const val DAY_SECONDS = 86_400L

/** What a Delete Older removes, and the protected items in its scope and age that stay. */
data class OlderCount(val deletes: Int, val protected: Int)

/**
 * What Delete Older with [days] in [scope] (null: every item) does at [now] (Unix seconds),
 * as the host decides it (ADRs 0095 and 0116).
 */
fun olderCount(inbox: Inbox, days: Int, now: Long, scope: CategoryScope? = null): OlderCount {
    val cutoff = now - days * DAY_SECONDS
    val (kept, deletes) = (inbox.items + inbox.done)
        .filter { it.created < cutoff && scope?.has(it) != false }
        .partition { it.protected != null }
    return OlderCount(deletes.size, kept.size)
}

fun daysText(days: Int) = if (days == 1) "1 day" else "$days days"

/** "Delete 12 News items older than 3 days?" */
fun deleteOlderQuestion(count: Int, days: Int, scope: CategoryScope?): String {
    val items = if (count == 1) "item" else "items"
    val what = when (scope) {
        null -> "$count $items"
        is CategoryScope.Named -> "$count ${scope.name} $items"
        CategoryScope.None -> "$count $items with no category"
    }
    return "Delete $what older than ${daysText(days)}?"
}

/** "2 protected items stay.", or null when none. */
fun protectedNote(count: Int): String? = when (count) {
    0 -> null
    1 -> "1 protected item stays."
    else -> "$count protected items stay."
}

/**
 * The scopes Delete Older offers: All, each category and No category; none while no item has a category.
 * The [filtered] scope stays even when its items just left.
 */
fun deleteScopes(categories: List<String>, filtered: CategoryScope?): List<CategoryScope?> {
    if (categories.isEmpty() && filtered == null) return emptyList()
    val named = (categories + listOfNotNull((filtered as? CategoryScope.Named)?.name)).distinct().map(CategoryScope::Named)
    return listOf(null) + named + CategoryScope.None
}

/** The request for a Delete Older in [scope]: an older host knows only `inbox-delete-older`, sent for every item. */
fun deleteOlderRequest(days: Int, scope: CategoryScope?): V2Request =
    scope?.let { V2Request.InboxDeleteCategory(days, it.wire) } ?: V2Request.InboxDeleteOlder(days)

/** The Inbox's More menu: Delete older than 1 to 30 days, in a scope, each after a confirmation. */
@Composable
fun InboxMoreMenu(model: NextModel, filtered: CategoryScope?) {
    var menu by remember { mutableStateOf(false) }
    var asking by remember { mutableStateOf<Int?>(null) }
    Box {
        IconButton({ menu = true }, Modifier.testTag("inbox.more")) {
            Icon(Icons.more, "More", tint = Palette.textSecondary)
        }
        DropdownMenu(menu, { menu = false }) {
            DropdownMenuItem({ Text("Delete older than…", color = Palette.textTertiary) }, {}, enabled = false)
            for (days in DELETE_OLDER_DAYS) {
                DropdownMenuItem({ Text(daysText(days)) }, {
                    menu = false
                    asking = days
                }, Modifier.testTag("inbox.older.$days"))
            }
        }
    }
    asking?.let { days ->
        DeleteOlderDialog(model.inbox, days, filtered, { scope ->
            asking = null
            model.inbox(deleteOlderRequest(days, scope))
        }) { asking = null }
    }
}

@Composable
private fun DeleteOlderDialog(inbox: Inbox, days: Int, initial: CategoryScope?, confirm: (CategoryScope?) -> Unit, close: () -> Unit) {
    var scope by remember { mutableStateOf(initial) }
    val count = olderCount(inbox, days, System.currentTimeMillis() / 1000, scope)
    val scopes = remember(inbox) { deleteScopes(categoriesOf(inbox), initial) }
    val body = @Composable { text: String ->
        Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
            if (scopes.isNotEmpty()) ScopeChips(scopes, scope) { scope = it }
            Text(text)
        }
    }
    if (count.deletes == 0) {
        AlertDialog(
            onDismissRequest = close,
            modifier = Modifier.testTag("inbox.older.dialog"),
            text = { body(listOfNotNull("No items are older than ${daysText(days)}.", protectedNote(count.protected)).joinToString(" ")) },
            confirmButton = { PrimaryButton("OK", close, Modifier.testTag("inbox.older.ok")) },
        )
        return
    }
    AlertDialog(
        onDismissRequest = close,
        modifier = Modifier.testTag("inbox.older.dialog"),
        title = { Text(deleteOlderQuestion(count.deletes, days, scope)) },
        text = { body(listOfNotNull(protectedNote(count.protected), "Open and Done items both go. This cannot be undone.").joinToString(" ")) },
        confirmButton = { DestructiveButton("Delete", { confirm(scope) }, Modifier.testTag("inbox.older.confirm")) },
        dismissButton = { LinkButton("Cancel", close) },
    )
}

@Composable
private fun ScopeChips(scopes: List<CategoryScope?>, picked: CategoryScope?, pick: (CategoryScope?) -> Unit) {
    FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        for (s in scopes) {
            FilterChip(s == picked, { pick(s) }, { Text(scopeTitle(s)) }, Modifier.testTag("inbox.older.scope.${s?.tag ?: "all"}"))
        }
    }
}
