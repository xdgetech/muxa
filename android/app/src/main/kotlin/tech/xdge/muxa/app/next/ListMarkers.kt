package tech.xdge.muxa.app.next

import android.content.ClipData
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.remember
import androidx.compose.ui.platform.ClipEntry
import androidx.compose.ui.platform.Clipboard
import androidx.compose.ui.platform.LocalClipboard
import com.mikepenz.markdown.compose.LocalBulletListHandler
import com.mikepenz.markdown.compose.LocalOrderedListHandler
import com.mikepenz.markdown.model.BulletHandler

/**
 * A list's bullets and numbers are texts of their own, which a selection copies on lines of their
 * own. Here each is marked with characters nobody sees, and becomes Markdown's marker when copied.
 */
@Composable
internal fun CopiesListMarkers(content: @Composable () -> Unit) {
    val clipboard = LocalClipboard.current
    val plain = remember(clipboard) { PlainListClipboard(clipboard) }
    CompositionLocalProvider(
        LocalClipboard provides plain,
        LocalBulletListHandler provides BulletHandler { _, _, _, _, _ -> "$MARK•$MARK " },
        LocalOrderedListHandler provides BulletHandler { _, _, index, listNumber, _ -> "$MARK${listNumber + index}.$MARK " },
        content = content,
    )
}

private class PlainListClipboard(private val clipboard: Clipboard) : Clipboard by clipboard {
    override suspend fun setClipEntry(clipEntry: ClipEntry?) {
        val text = clipEntry?.clipData?.takeIf { it.itemCount > 0 }?.getItemAt(0)?.text
        clipboard.setClipEntry(if (text == null) clipEntry else ClipEntry(ClipData.newPlainText("muxa chat", plainListText(text.toString()))))
    }
}

/** [text] with each marked bullet as `- ` and each marked number as `1. `, on the line of its item. */
internal fun plainListText(text: String): String =
    MARKER.replace(text) { found -> (if (found.groupValues[1] == "•") "-" else found.groupValues[1]) + " " }.replace(MARK, "")

/** A word joiner: it has no width. */
private const val MARK = "\u2060"
private val MARKER = Regex("$MARK([^$MARK\n]*)$MARK\\s*")
