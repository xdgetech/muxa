package tech.xdge.muxa.app

import android.content.Intent
import androidx.compose.ui.test.ExperimentalTestApi
import androidx.compose.ui.test.SemanticsMatcher
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.hasContentDescription
import androidx.compose.ui.test.hasTestTag
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.test.performScrollToIndex
import androidx.compose.ui.test.waitUntilAtLeastOneExists
import androidx.compose.ui.test.waitUntilDoesNotExist
import androidx.test.core.app.ActivityScenario
import androidx.test.core.app.ApplicationProvider
import org.junit.After
import org.junit.Before
import org.junit.Rule
import org.junit.Test

/** Images in the replies of a Chat (ADR 0151). */
@OptIn(ExperimentalTestApi::class)
class ChatImagesTest {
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
        compose.waitUntilAtLeastOneExists(hasTestTag("chat.assistant"), TIMEOUT)
    }

    @After
    fun close() {
        scenario?.close()
    }

    @Test
    fun aReplyShowsItsImagesAndWhyOneIsGone() {
        reach(GONE, hasTestTag("chat.image.error") and hasText("The image is not on the host."))
        compose.onNode(hasText("A logo on the web")).assertExists()
        reach(BOTH, picture("Layout A and B side by side"))
        reach(BOTH, picture("Layout A on a phone"))
    }

    @Test
    fun anImageOpensLarge() {
        reach(BOTH, picture("Layout A and B side by side"))
        compose.onNode(picture("Layout A and B side by side")).performScrollTo().performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("chat.viewer.image"), TIMEOUT)
        compose.onNodeWithTag("chat.viewer.image").assertIsDisplayed()
        compose.onNodeWithTag("chat.viewer.close").performClick()
        compose.waitUntilDoesNotExist(hasTestTag("chat.viewer.image"), TIMEOUT)
    }

    @Test
    fun imagesTheAgentOpenedAreFolded() {
        reach(SEEN, hasTestTag("chat.tool.images"))
        compose.onNodeWithTag("chat.tool.images.unknown").assertDoesNotExist()
        compose.onNodeWithTag("chat.tool.images").performScrollTo().performClick()
        reach(SEEN, picture("phone.png"))
        reach(SEEN, hasTestTag("chat.tool.images.unknown"))
        reach(MADE, picture("Generated image"))
    }

    /** Rows grow when their Markdown is read, so one scroll may not be enough. */
    private fun reach(row: Int, target: SemanticsMatcher) {
        compose.waitUntil("row $row shows ${target.description}", TIMEOUT) {
            compose.onNodeWithTag("chat.list").performScrollToIndex(row)
            compose.onAllNodes(target).fetchSemanticsNodes().isNotEmpty()
        }
    }

    private fun picture(name: String) = hasTestTag("chat.image") and hasContentDescription(name)

    private companion object {
        const val TIMEOUT = 10_000L
        const val MADE = 49
        const val SEEN = 50
        const val BOTH = 51
        const val GONE = 52
    }
}
