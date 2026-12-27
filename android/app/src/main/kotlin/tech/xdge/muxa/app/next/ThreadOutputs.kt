package tech.xdge.muxa.app.next

import android.content.Context
import android.content.Intent
import android.graphics.BitmapFactory
import android.net.Uri
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import tech.xdge.muxa.app.ui.Icons
import tech.xdge.muxa.app.ui.LinkButton
import tech.xdge.muxa.app.ui.Palette
import tech.xdge.muxa.v2.OutputKind
import tech.xdge.muxa.v2.OutputZip
import tech.xdge.muxa.v2.ReaderContent
import tech.xdge.muxa.v2.ReaderEntry
import tech.xdge.muxa.v2.ReaderKind
import tech.xdge.muxa.v2.Terminal
import tech.xdge.muxa.v2.ThreadRecord
import tech.xdge.muxa.v2.WorkThread

/** A file that a review in the Thread named. [at] is Unix seconds of the review: a newer one may name new content. */
data class ThreadOutput(val terminal: String, val at: Long, val path: String) {
    val name: String get() = path.substringAfterLast('/')
    val kind: OutputKind get() = OutputKind.of(path)
}

/**
 * What the Thread's Tasks made, as tiles (ADR 0132): the files and links their last reviews named,
 * and the changes. [show] opens a file large, with the page's buttons under it.
 */
@Composable
fun ThreadOutputs(model: NextModel, thread: WorkThread, topic: ThreadTopic, record: ThreadRecord?, show: (List<ThreadOutput>, ThreadOutput) -> Unit) {
    val context = LocalContext.current
    val outputs = record?.newestOutputs.orEmpty()
    val files = outputs.flatMap { o -> o.files.map { ThreadOutput(o.terminal, o.at, it) } }
    val links = outputs.flatMap { it.links }
    // The working place of the picked card's Task, or of the newest Task that has one.
    val place = (listOfNotNull(topic.agent) + thread.tasks.reversed().map { it.terminal })
        .firstNotNullOfOrNull { id -> model.terminals.firstOrNull { it.id == id && it.taskDir != null } }
    var changed by remember(place?.id) { mutableStateOf(emptyList<ReaderEntry>()) }
    LaunchedEffect(place?.id, place?.status?.state, record?.log?.size) {
        // Uncommitted, then the branch's; one row per file.
        val list = place?.let { model.changesList(it.id) }
        changed = (list?.entries.orEmpty() + list?.branch?.entries.orEmpty()).distinctBy { it.path }
    }
    var reading by remember { mutableStateOf<Pair<Terminal, ReaderKind>?>(null) }
    val download = remember { OutputDownload() }
    if (files.isNotEmpty() || links.isNotEmpty() || place != null) {
        Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text("Outputs", Modifier.weight(1f), fontSize = 13.sp, color = Palette.textSecondary)
                if (files.isNotEmpty()) OutputDownloadButton(model, thread.id, download) { OutputZip(thread.title, thread.tasks, outputs) }
                if (place != null) LinkButton("All Files", { reading = place to ReaderKind.DOCS }, Modifier.testTag("thread.files.all"))
            }
            OutputDownloadResult(download)
            FlowRow(horizontalArrangement = Arrangement.spacedBy(10.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                for (f in files) Tile(f.name, f.kind.title, "thread.output.${f.path}", { show(files, f) }) { Preview(model, thread.id, f) }
                links.forEachIndexed { n, link ->
                    Tile(link.title ?: link.url, "Link", "thread.link.$n", { openWeb(context, link.url) }) { Symbol(Icons.newWindow) }
                }
                if (place != null && changed.isNotEmpty()) {
                    Tile(
                        if (changed.size == 1) "1 changed file" else "${changed.size} changed files",
                        "+${changed.sumOf { it.added ?: 0 }} −${changed.sumOf { it.removed ?: 0 }}", "thread.changes",
                        { reading = place to ReaderKind.CHANGES },
                    ) { Symbol(Icons.changes) }
                }
            }
        }
    }
    reading?.let { (terminal, kind) -> ItemReader(model, terminal, null, kind) { reading = null } }
}

@Composable
private fun Tile(name: String, detail: String, tag: String, open: () -> Unit, preview: @Composable () -> Unit) {
    Column(
        Modifier.width(TILE).clip(SHAPE).background(Palette.surface).border(1.dp, Palette.border, SHAPE).clickable(onClick = open).testTag(tag),
    ) {
        Box(Modifier.fillMaxWidth().height(76.dp), contentAlignment = Alignment.Center) { preview() }
        Column(Modifier.padding(8.dp)) {
            Text(name, fontSize = 13.sp, maxLines = 1, overflow = TextOverflow.MiddleEllipsis)
            Text(detail, fontSize = 12.sp, color = Palette.textSecondary, maxLines = 1)
        }
    }
}

@Composable
private fun Symbol(icon: ImageVector) {
    Box(Modifier.fillMaxSize().background(Palette.raised), contentAlignment = Alignment.Center) { Icon(icon, null, tint = Palette.textSecondary) }
}

/** An image shows itself; another file shows its type. */
@Composable
private fun Preview(model: NextModel, thread: String, output: ThreadOutput) {
    val image by produceState<ImageBitmap?>(null, output) {
        if (output.kind == OutputKind.IMAGE) value = model.threadOutput(thread, output.terminal, output.path).getOrNull()?.bitmap(THUMBNAIL)
    }
    val shown = image
    if (shown != null) {
        Image(shown, null, Modifier.fillMaxSize(), alignment = Alignment.TopCenter, contentScale = ContentScale.Crop)
    } else {
        Symbol(if (output.kind == OutputKind.IMAGE) Icons.image else Icons.document)
    }
}

/** Decoded off the main thread, at least [atLeast] pixels wide where the image is. */
internal suspend fun ReaderContent.bitmap(atLeast: Int): ImageBitmap? = withContext(Dispatchers.Default) {
    val data = bytes ?: return@withContext null
    val options = BitmapFactory.Options().apply { inJustDecodeBounds = true }
    BitmapFactory.decodeByteArray(data, 0, data.size, options)
    var sample = 1
    while (options.outWidth / (sample * 2) >= atLeast) sample *= 2
    BitmapFactory.decodeByteArray(data, 0, data.size, BitmapFactory.Options().apply { inSampleSize = sample })?.asImageBitmap()
}

/** Only a web link: an agent wrote it. */
internal fun openWeb(context: Context, href: String) {
    val uri = Uri.parse(href)
    if (uri.scheme == "http" || uri.scheme == "https") runCatching { context.startActivity(Intent(Intent.ACTION_VIEW, uri)) }
}

private val OutputKind.title: String
    get() = when (this) {
        OutputKind.IMAGE -> "Image"
        OutputKind.HTML -> "HTML"
        OutputKind.MARKDOWN -> "Markdown"
        OutputKind.TEXT -> "File"
    }

/** Three in a row on a narrow phone. */
private val TILE = 104.dp
private val SHAPE = RoundedCornerShape(10.dp)
private const val THUMBNAIL = 320
