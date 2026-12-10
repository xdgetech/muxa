package tech.xdge.muxa.app.next

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import tech.xdge.muxa.v2.Inbox
import tech.xdge.muxa.v2.InboxItem
import tech.xdge.muxa.v2.ItemKind
import tech.xdge.muxa.v2.V2Request

class InboxDeleteOlderTest {
    private val now = 1_764_000_000L
    private val day = 86_400L

    private fun item(id: String, age: Long, category: String? = null, protected: Boolean = false) =
        InboxItem(id, ItemKind.TODO, id, created = now - age, source = "capture", category = category, protected = now.takeIf { protected })

    @Test
    fun theCountTakesOpenAndDoneItemsOlderThanTheDays() {
        val inbox = Inbox(
            1,
            items = listOf(item("new", day - 1), item("old", 2 * day), item("exact", day)),
            done = listOf(item("done-old", 4 * day)),
        )
        // Exactly a day old is not older than a day, as the host's cutoff is strict.
        assertEquals(OlderCount(2, 0), olderCount(inbox, 1, now))
        assertEquals(OlderCount(1, 0), olderCount(inbox, 3, now))
        assertEquals(OlderCount(0, 0), olderCount(inbox, 5, now))
    }

    @Test
    fun theCountLeavesOutProtectedItemsAndKeepsToTheScope() {
        val inbox = Inbox(
            1,
            items = listOf(
                item("news", 2 * day, "News"), item("kept", 2 * day, "News", protected = true),
                item("work", 2 * day, "Work"), item("plain", 2 * day), item("new-news", 0, "News"),
            ),
            done = listOf(item("done-news", 9 * day, "News"), item("done-plain", 9 * day, protected = true)),
        )
        assertEquals(OlderCount(4, 2), olderCount(inbox, 1, now))
        assertEquals(OlderCount(2, 1), olderCount(inbox, 1, now, CategoryScope.Named("News")))
        assertEquals(OlderCount(1, 1), olderCount(inbox, 1, now, CategoryScope.None))
        assertEquals(OlderCount(0, 0), olderCount(inbox, 1, now, CategoryScope.Named("Family")))
        assertEquals(listOf("News", "Work"), categoriesOf(inbox))
    }

    @Test
    fun theQuestionNamesTheScopeAndTheProtectedItemsThatStay() {
        assertEquals("Delete 12 News items older than 3 days?", deleteOlderQuestion(12, 3, CategoryScope.Named("News")))
        assertEquals("Delete 1 item older than 1 day?", deleteOlderQuestion(1, 1, null))
        assertEquals("Delete 2 items with no category older than 7 days?", deleteOlderQuestion(2, 7, CategoryScope.None))
        assertEquals("2 protected items stay.", protectedNote(2))
        assertEquals("1 protected item stays.", protectedNote(1))
        assertNull(protectedNote(0))
    }

    @Test
    fun allSendsDeleteOlderAndAScopeSendsDeleteCategory() {
        assertEquals(V2Request.InboxDeleteOlder(30), deleteOlderRequest(30, null))
        assertEquals(V2Request.InboxDeleteCategory(5, "News"), deleteOlderRequest(5, CategoryScope.Named("News")))
        assertEquals(V2Request.InboxDeleteCategory(5, ""), deleteOlderRequest(5, CategoryScope.None))
    }

    @Test
    fun scopesShowOnlyOnceAnItemHasACategory() {
        assertTrue(deleteScopes(emptyList(), null).isEmpty())
        assertEquals(listOf(null, CategoryScope.Named("News"), CategoryScope.None), deleteScopes(listOf("News"), null))
        // The filtered category stays pickable after its last item left.
        assertEquals(listOf(null, CategoryScope.Named("Work"), CategoryScope.None), deleteScopes(emptyList(), CategoryScope.Named("Work")))
    }

    @Test
    fun theFilterTakesOneCategoryOrNone() {
        val news = item("news", 0, "News")
        val plain = item("plain", 0)
        assertTrue(InboxFilter().shows(news) && InboxFilter().shows(plain))
        assertEquals(listOf(true, false), listOf(news, plain).map(InboxFilter(category = CategoryScope.Named("News"))::shows))
        assertEquals(listOf(false, true), listOf(news, plain).map(InboxFilter(category = CategoryScope.None)::shows))
        // Reordering stays off in a list narrowed to a category.
        assertTrue(InboxFilter(category = CategoryScope.None).narrows)
    }

    @Test
    fun daysReadInTheSingularForOne() {
        assertEquals("1 day", daysText(1))
        assertEquals("3 days", daysText(3))
        assertEquals(listOf(1, 3, 5, 7, 30), DELETE_OLDER_DAYS)
    }
}
