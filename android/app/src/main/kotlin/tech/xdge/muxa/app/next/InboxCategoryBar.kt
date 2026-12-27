package tech.xdge.muxa.app.next

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import tech.xdge.muxa.app.ui.Icons
import tech.xdge.muxa.app.ui.Palette
import tech.xdge.muxa.app.ui.categoryColor
import tech.xdge.muxa.v2.Inbox

/**
 * The Inbox's categories as a row of chips (ADR 0118): All, each label, then
 * No category. It shows which one is picked; All or the picked chip again
 * brings back every item. Absent while no item has a category.
 */
@Composable
fun InboxCategoryBar(inbox: Inbox, filter: InboxFilter, change: (InboxFilter) -> Unit) {
    val options = categoryOptions(categoriesOf(inbox), filter.category)
    if (options.isEmpty()) return
    // Counts follow the kind and Workspace, so each chip says what picking it shows.
    val pool = inbox.items.filter(InboxFilter(kind = filter.kind, workspace = filter.workspace)::shows)
    Row(
        Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()).testTag("inbox.categories"),
        horizontalArrangement = Arrangement.spacedBy(6.dp),
    ) {
        BarChip("All", pool.size, null, filter.category == null, "inbox.category.all") { change(filter.copy(category = null)) }
        for (scope in options) {
            val tint = (scope as? CategoryScope.Named)?.let { categoryColor(it.name) }
            BarChip(scopeTitle(scope), pool.count(scope::has), tint, filter.category == scope, "inbox.category.${scope.tag}") {
                change(filter.copy(category = if (filter.category == scope) null else scope))
            }
        }
    }
}

/** Each label, then No category; none while no item has one, except [picked], which stays so it can be cleared. */
fun categoryOptions(labels: List<String>, picked: CategoryScope?): List<CategoryScope> {
    if (labels.isEmpty()) return listOfNotNull(picked)
    val all = labels.map(CategoryScope::Named) + CategoryScope.None
    return if (picked == null || picked in all) all else all + picked
}

@Composable
private fun BarChip(title: String, count: Int, tint: Color?, on: Boolean, tag: String, onClick: () -> Unit) {
    val shape = RoundedCornerShape(50)
    // The chip is drawn small; its touch target keeps the minimum height.
    Box(
        Modifier.heightIn(min = 48.dp).semantics { selected = on }.clickable(role = Role.Tab, onClick = onClick).testTag(tag),
        contentAlignment = Alignment.Center,
    ) {
        Row(
            Modifier.background(if (on) Palette.text else Color.Transparent, shape)
                .border(1.dp, if (on) Palette.text else Palette.borderStrong, shape)
                .padding(horizontal = 10.dp, vertical = 5.dp),
            horizontalArrangement = Arrangement.spacedBy(5.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            tint?.let { Box(Modifier.size(7.dp).background(it, CircleShape)) }
            Text(title, fontSize = 12.5.sp, color = if (on) Palette.ground else Palette.textSecondary, maxLines = 1)
            Text("$count", fontSize = 12.5.sp, color = if (on) Palette.ground.copy(alpha = 0.6f) else Palette.textTertiary)
        }
    }
}

/** While a filter is on: how many items show, and the kind and Workspace filters with a button each to clear them. */
@Composable
fun InboxFilterStrip(filter: InboxFilter, total: Int, shown: Int, title: String? = null, change: (InboxFilter) -> Unit) {
    if (!filter.narrows) return
    Row(
        Modifier.fillMaxWidth().testTag("inbox.filter.strip"),
        horizontalArrangement = Arrangement.spacedBy(8.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        title?.let { Text(it, fontSize = 12.5.sp, color = Palette.textSecondary, fontWeight = FontWeight.SemiBold, maxLines = 1) }
        Text("$shown of $total", fontSize = 12.5.sp, color = Palette.textTertiary)
        filter.kind?.let { ClearChip(it.title, "inbox.filter.clear.kind") { change(filter.copy(kind = null)) } }
        filter.workspace?.let { ClearChip(it, "inbox.filter.clear.workspace") { change(filter.copy(workspace = null)) } }
        Spacer(Modifier.weight(1f))
    }
}

@Composable
private fun ClearChip(title: String, tag: String, onClick: () -> Unit) {
    Box(
        Modifier.heightIn(min = 48.dp).clickable(onClickLabel = "Clear $title", onClick = onClick).testTag(tag),
        contentAlignment = Alignment.Center,
    ) {
        Row(
            Modifier.background(Palette.control, RoundedCornerShape(50)).padding(horizontal = 8.dp, vertical = 4.dp),
            horizontalArrangement = Arrangement.spacedBy(4.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Text(title, fontSize = 12.5.sp, color = Palette.textSecondary, maxLines = 1)
            Icon(Icons.close, "Clear $title", Modifier.size(12.dp), tint = Palette.textSecondary)
        }
    }
}
