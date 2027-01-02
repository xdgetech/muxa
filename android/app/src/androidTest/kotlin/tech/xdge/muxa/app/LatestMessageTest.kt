package tech.xdge.muxa.app

import android.content.Intent
import androidx.compose.ui.test.ExperimentalTestApi
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.hasContentDescription
import androidx.compose.ui.test.hasTestTag
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onLast
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performTextInput
import androidx.compose.ui.test.performTouchInput
import androidx.compose.ui.test.swipeDown
import androidx.compose.ui.test.swipeUp
import androidx.compose.ui.test.waitUntilAtLeastOneExists
import androidx.compose.ui.test.waitUntilDoesNotExist
import androidx.test.core.app.ActivityScenario
import androidx.test.core.app.ApplicationProvider
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test

/** The way back to the end of a long Chat with images, whose agent answers line by line. */
@OptIn(ExperimentalTestApi::class)
class LatestMessageTest {
    @get:Rule
    val compose = createEmptyComposeRule()
    private var scenario: ActivityScenario<MainActivity>? = null

    @Before
    fun openChat() {
        val context = ApplicationProvider.getApplicationContext<MuxaApplication>()
        scenario = ActivityScenario.launch(Intent(context, MainActivity::class.java).putExtra(MainActivity.EXTRA_DEMO_IMAGES, true))
        compose.waitUntilAtLeastOneExists(hasTestTag("item.d1"), TIMEOUT)
        compose.onNodeWithTag("mode.work").performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("work.thread.th1"), TIMEOUT)
        compose.onNodeWithTag("work.thread.th1").performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("thread.chat"), TIMEOUT)
        compose.onNodeWithTag("thread.chat").performClick()
        // A long Chat opens at its end.
        compose.waitUntilAtLeastOneExists(hasText(END), TIMEOUT)
    }

    @After
    fun close() {
        scenario?.close()
    }

    @Test
    fun theButtonGoesToTheEndOfALongChat() {
        compose.onNodeWithTag("chat.latest").assertDoesNotExist()
        repeat(4) { up() }
        compose.onNode(hasContentDescription("Go to the latest message")).assertIsDisplayed()
        assertTrue("it covers no text", bounds("chat.list").bottom <= bounds("chat.latest").top)
        assertTrue("it is over the field", bounds("chat.latest").bottom <= bounds("chat.field").top)
        compose.onNodeWithTag("chat.latest").performClick()
        compose.waitUntilDoesNotExist(hasTestTag("chat.latest"), TIMEOUT)
        compose.waitUntilAtLeastOneExists(hasText(END), TIMEOUT)
        compose.onNode(hasText(END)).assertIsDisplayed()
        up()
        compose.onNodeWithTag("chat.latest").assertExists()
        repeat(3) { compose.onNodeWithTag("chat.list").performTouchInput { swipeUp() } }
        compose.waitUntilDoesNotExist(hasTestTag("chat.latest"), TIMEOUT)
    }

    @Test
    fun aReplyThatGrowsIsFollowedOnlyFromTheEnd() {
        compose.onNodeWithTag("chat.field").performTextInput("Go on")
        compose.onNodeWithTag("chat.send").performClick()
        compose.waitUntilAtLeastOneExists(hasText("Step 6 of 30 is done."), TIMEOUT)
        compose.onNodeWithTag("chat.latest").assertDoesNotExist()
        repeat(4) { up() }
        val before = tops()
        compose.waitUntilAtLeastOneExists(hasContentDescription("Go to the new messages"), TIMEOUT)
        Thread.sleep(1_500)
        assertEquals("what the user reads stays", before, tops())
        compose.onNodeWithTag("chat.latest").performClick()
        compose.waitUntilAtLeastOneExists(hasText("Step 16 of 30 is done."), TIMEOUT)
        compose.onAllNodes(hasText("Step 16 of 30 is done.")).onLast().assertIsDisplayed()
        compose.onNodeWithTag("chat.latest").assertDoesNotExist()
    }

    private fun up() {
        compose.onNodeWithTag("chat.list").performTouchInput { swipeDown() }
        compose.waitForIdle()
    }

    private fun bounds(tag: String) = compose.onNodeWithTag(tag).fetchSemanticsNode().boundsInRoot

    private fun tops() = compose.onAllNodes(hasTestTag("chat.user")).fetchSemanticsNodes().map { it.boundsInRoot.top }

    private companion object {
        const val TIMEOUT = 20_000L
        const val END = "Which layout do you want?"
    }
}
