package tech.xdge.muxa.app.next

import androidx.compose.foundation.Image
import androidx.compose.foundation.gestures.detectHorizontalDragGestures
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.layout.size
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import tech.xdge.muxa.app.reader.HtmlWebView
import tech.xdge.muxa.app.reader.ReaderWebView
import tech.xdge.muxa.app.ui.Icons
import tech.xdge.muxa.app.ui.LinkButton
import tech.xdge.muxa.app.ui.Palette
import tech.xdge.muxa.v2.OutputKind
import tech.xdge.muxa.v2.ReaderContent
import tech.xdge.muxa.v2.WorkThread

/** One output of a Thread, large, with the Thread's buttons under it, so the user decides while they look (ADR 0132). */
@Composable
fun OutputViewer(
    model: NextModel,
    thread: WorkThread,
    files: List<ThreadOutput>,
    first: ThreadOutput,
    close: () -> Unit,
    dock: @Composable (ThreadOutput) -> Unit,
) {
    var at by remember { mutableIntStateOf(files.indexOf(first).coerceAtLeast(0)) }
    val file = files.getOrNull(at) ?: return
    // With the file it is of: a new file shows before its content is read.
    val read by produceState<Pair<ThreadOutput, Result<ReaderContent>>?>(null, file) {
        value = file to model.threadOutput(thread.id, file.terminal, file.path)
    }
    val content = read?.takeIf { it.first == file }?.second
    fun moved(by: Int): Boolean {
        if (at + by !in files.indices) return false
        at += by
        return true
    }
    Dialog(close, DialogProperties(usePlatformDefaultWidth = false, decorFitsSystemWindows = false)) {
        val step = arrowSteps { moved(it) }
        Surface(Modifier.fillMaxSize(), color = Palette.ground) {
            Column(Modifier.safeDrawingPadding().imePadding()) {
                Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                    LinkButton("Done", close, Modifier.testTag("output.close"))
                    Column(Modifier.weight(1f), horizontalAlignment = Alignment.CenterHorizontally) {
                        Text(file.name, Modifier.testTag("output.title"), fontSize = 16.sp, fontWeight = FontWeight.SemiBold, maxLines = 1, overflow = TextOverflow.MiddleEllipsis)
                        Text(
                            listOfNotNull("${at + 1} of ${files.size}", thread.tasks.firstOrNull { it.terminal == file.terminal }?.title).joinToString(" · "),
                            Modifier.testTag("output.position"), fontSize = 12.sp, color = Palette.textSecondary, maxLines = 1, overflow = TextOverflow.Ellipsis,
                        )
                    }
                    IconButton({ step(-1) }, Modifier.testTag("output.previous"), enabled = at > 0) { Icon(Icons.backChevron, "Previous Output", Modifier.size(18.dp)) }
                    IconButton({ step(1) }, Modifier.testTag("output.next"), enabled = at < files.lastIndex) { Icon(Icons.chevron, "Next Output") }
                }
                Box(Modifier.weight(1f).fillMaxWidth(), contentAlignment = Alignment.Center) {
                    when {
                        content == null -> CircularProgressIndicator()
                        content.isFailure -> Text(
                            content.exceptionOrNull()?.message ?: "Cannot open the file.", Modifier.padding(24.dp).testTag("output.error"), color = Palette.textSecondary,
                        )
                        else -> key(file) { Shown(file, content.getOrThrow(), step) }
                    }
                }
                dock(file)
            }
        }
    }
}

@Composable
private fun Shown(file: ThreadOutput, content: ReaderContent, step: (Int) -> Unit) {
    val context = LocalContext.current
    val text = content.text
    when (file.kind) {
        OutputKind.IMAGE -> {
            val image by produceState<Result<ImageBitmap?>?>(null, content) { value = Result.success(content.bitmap(LARGE)) }
            val decoded = image ?: return
            val shown = decoded.getOrNull()
            if (shown == null) return Empty("Not an image.")
            Image(
                shown, file.name,
                Modifier.fillMaxSize().padding(12.dp).testTag("output.image").pointerInput(file) {
                    var moved = 0f
                    detectHorizontalDragGestures(onDragStart = { moved = 0f }, onDragEnd = {
                        if (moved > SWIPE.toPx()) step(-1) else if (moved < -SWIPE.toPx()) step(1)
                    }) { _, by -> moved += by }
                },
                contentScale = ContentScale.Fit,
            )
        }
        OutputKind.HTML -> HtmlWebView(text.orEmpty(), Modifier.fillMaxSize())
        else -> if (text == null) {
            Empty("A binary file.")
        } else {
            val page = if (file.kind == OutputKind.MARKDOWN) text else fenced(text)
            ReaderWebView(page, content.path, diff = false, { href, _ -> openWeb(context, href) }, Modifier.fillMaxSize())
        }
    }
}

/** The text as one code block, whatever backticks it has itself. */
internal fun fenced(text: String): String {
    val longest = Regex("`+").findAll(text).maxOfOrNull { it.value.length } ?: 0
    val fence = "`".repeat(maxOf(3, longest + 1))
    return "$fence\n$text\n$fence"
}

private const val LARGE = 2048
private val SWIPE = 40.dp
