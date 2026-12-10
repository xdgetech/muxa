package tech.xdge.muxa.app.next

import tech.xdge.muxa.v2.Inbox
import tech.xdge.muxa.v2.InboxItem

/** One category of a Routine's items, or the items with none (ADR 0116). Null where a scope is optional means every item. */
sealed interface CategoryScope {
    /** What `inbox-delete-category` takes: the label, or `""` for none. */
    val wire: String

    /** Its test tags end in it. */
    val tag: String

    fun has(item: InboxItem): Boolean

    data class Named(val name: String) : CategoryScope {
        override val wire get() = name
        override val tag get() = name
        override fun has(item: InboxItem) = item.category == name
    }

    data object None : CategoryScope {
        override val wire get() = ""
        override val tag get() = "none"
        override fun has(item: InboxItem) = item.category == null
    }
}

/** The categories the open and done items carry, sorted; empty when none has one. */
fun categoriesOf(inbox: Inbox): List<String> = (inbox.items + inbox.done).mapNotNull { it.category }.distinct().sorted()

fun scopeTitle(scope: CategoryScope?) = when (scope) {
    null -> "All"
    is CategoryScope.Named -> scope.name
    CategoryScope.None -> "No category"
}
