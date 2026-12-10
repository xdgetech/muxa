package tech.xdge.muxa.app.next

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test
import tech.xdge.muxa.v2.Inbox
import tech.xdge.muxa.v2.InboxItem
import tech.xdge.muxa.v2.ItemKind

class InboxFilterTest {
    private fun item(id: String, category: String? = null, kind: ItemKind = ItemKind.READ) =
        InboxItem(id, kind, id, created = 1L, source = "routine", category = category)

    private val inbox = Inbox(
        1,
        items = listOf(item("plan", kind = ItemKind.TODO), item("swift", "News"), item("brief", "Chief of Staff"), item("sqlite", "News")),
        done = listOf(item("old-news", "News"), item("old-plain")),
    )
    private val news = InboxFilter(category = CategoryScope.Named("News"))

    @Test
    fun doneItemsFollowTheCategory() {
        assertEquals(listOf("old-news"), inbox.done.filter(news::shows).map { it.id })
        assertEquals(listOf("old-plain"), inbox.done.filter(InboxFilter(category = CategoryScope.None)::shows).map { it.id })
    }

    @Test
    fun aNewFilterKeepsAShownItemElseTakesTheFirst() {
        assertEquals("sqlite", news.selection("sqlite", inbox))
        assertEquals("swift", news.selection("plan", inbox))
        assertEquals("old-news", news.copy(showDone = true).selection("old-news", inbox))
        assertNull(InboxFilter(category = CategoryScope.Named("Gone")).selection("plan", inbox))
    }

    @Test
    fun theBarListsLabelsThenNoCategoryAndKeepsAPickedOne() {
        val labels = categoriesOf(inbox)
        assertEquals(
            listOf(CategoryScope.Named("Chief of Staff"), CategoryScope.Named("News"), CategoryScope.None),
            categoryOptions(labels, null),
        )
        assertEquals(listOf(CategoryScope.Named("Gone")), categoryOptions(emptyList(), CategoryScope.Named("Gone")))
        assertEquals(emptyList<CategoryScope>(), categoryOptions(emptyList(), null))
    }

    @Test
    fun theTitleAndEmptyTextNameThePickedCategory() {
        assertEquals("Inbox · News", news.title)
        assertEquals("Inbox", InboxFilter().title)
        assertEquals("Nothing in News.", news.emptyText(inboxEmpty = false))
        assertEquals("Nothing matches the filter.", news.copy(kind = ItemKind.TODO).emptyText(inboxEmpty = false))
        assertEquals("Nothing to do.", news.emptyText(inboxEmpty = true))
    }
}
