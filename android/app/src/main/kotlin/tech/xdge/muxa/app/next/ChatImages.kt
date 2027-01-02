package tech.xdge.muxa.app.next

import android.util.LruCache
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.gestures.rememberTransformableState
import androidx.compose.foundation.gestures.transformable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.selection.DisableSelection
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.IntSize
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import tech.xdge.muxa.app.ui.LinkButton
import tech.xdge.muxa.app.ui.Palette
import tech.xdge.muxa.v2.ChatImage
import tech.xdge.muxa.v2.ReaderContent

/**
 * How one message of a Chat gets and opens the images it names (ADR 0151). [key] is of the message:
 * another message may name the same file after it changed.
 */
class ChatImageSource(
    private val key: String,
    private val read: suspend (String) -> Result<ReaderContent>,
    val open: (OpenedChatImage) -> Unit,
) {
    fun known(path: String): LoadedChatImage? = cache.get(name(path))

    /** One image at a time goes over the connection, so the terminal and the Chat's text get their turn between two. */
    suspend fun load(path: String): Result<LoadedChatImage> = turn.withLock {
        known(path)?.let { return@withLock Result.success(it) }
        val content = read(path).getOrElse { return@withLock Result.failure(it) }
        val preview = content.bitmap(PREVIEW) ?: return@withLock Result.failure(IllegalStateException("This device cannot show the image."))
        Result.success(LoadedChatImage(content, preview).also { cache.put(name(path), it) })
    }

    private fun name(path: String) = "$key\n$path"

    private companion object {
        const val CACHE_BYTES = 64 shl 20
        val turn = Mutex()
        val cache = object : LruCache<String, LoadedChatImage>(CACHE_BYTES) {
            override fun sizeOf(key: String, value: LoadedChatImage) = value.bytes
        }
    }
}

/** [preview] is smaller than the file: a Chat may show many. */
class LoadedChatImage(val content: ReaderContent, val preview: ImageBitmap) {
    val bytes: Int get() = preview.width * preview.height * 4 + (content.data?.length ?: 0)
}

/** An image of a Chat, large. */
class OpenedChatImage(val title: String, val content: ReaderContent)

/**
 * An image of a Chat in a box whose height never changes: not when it loads and not when it cannot,
 * so the text the user reads stays where it is.
 */
@Composable
internal fun ChatImageCard(image: NamedImage, source: ChatImageSource, modifier: Modifier = Modifier) {
    val path = image.path ?: return
    var tries by remember { mutableIntStateOf(0) }
    var result by remember(source, path) { mutableStateOf(source.known(path)?.let { Result.success(it) }) }
    LaunchedEffect(source, path, tries) {
        if (result?.isSuccess == true) return@LaunchedEffect
        result = null
        result = source.load(path)
    }
    val name = image.alt.ifEmpty { path.substringAfterLast('/') }
    val loaded = result?.getOrNull()
    val why = result?.exceptionOrNull()
    val shape = RoundedCornerShape(10.dp)
    DisableSelection {
        Box(
            modifier.widthIn(max = CARD_WIDTH.dp).fillMaxWidth().height(CARD_HEIGHT.dp).clip(shape).background(Palette.raised).border(1.dp, Palette.border, shape)
                .clickable(enabled = result != null, onClickLabel = if (loaded != null) "Open the image" else "Try again", role = Role.Button) {
                    if (loaded != null) source.open(OpenedChatImage(name, loaded.content)) else tries += 1
                }
                .testTag(if (loaded != null) "chat.image" else if (why != null) "chat.image.error" else "chat.image.loading")
                .semantics { if (why == null) contentDescription = if (loaded != null) name else "Loading $name" }
                .padding(8.dp),
            contentAlignment = Alignment.Center,
        ) {
            when {
                loaded != null -> Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(6.dp)) {
                    Image(loaded.preview, null, Modifier.weight(1f).fillMaxWidth(), contentScale = ContentScale.Inside)
                    if (image.alt.isNotEmpty()) Text(image.alt, fontSize = 12.sp, color = Palette.textSecondary, maxLines = 1, overflow = TextOverflow.Ellipsis)
                }
                why != null -> Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(6.dp)) {
                    Text(name, fontSize = 14.sp, textAlign = TextAlign.Center, maxLines = 3, overflow = TextOverflow.Ellipsis)
                    Text(
                        why.message ?: "Cannot read the image.", fontSize = 12.sp, lineHeight = 16.sp, color = Palette.textSecondary,
                        textAlign = TextAlign.Center, maxLines = 4, overflow = TextOverflow.Ellipsis,
                    )
                }
                else -> CircularProgressIndicator()
            }
        }
    }
}

/**
 * The images of a tool's result. A generated one shows; those the agent only opened to look at stay
 * folded, so they do not fill the Chat.
 */
@Composable
internal fun ToolImages(images: List<ChatImage>, source: ChatImageSource) {
    var open by rememberSaveable { mutableStateOf(false) }
    val (made, seen) = images.partition { it.made }
    val unknown = seen.count { it.path == null }
    Column(Modifier.padding(top = 6.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
        for (image in made) ChatImageCard(NamedImage("Generated image", image.path), source)
        if (seen.isEmpty()) return@Column
        Text(
            (if (open) "▾ " else "▸ ") + if (seen.size == 1) "1 image opened" else "${seen.size} images opened",
            Modifier.clickable(role = Role.Button) { open = !open }.heightIn(min = 48.dp).padding(vertical = 14.dp)
                .testTag("chat.tool.images").semantics { stateDescription = if (open) "Expanded" else "Collapsed" },
            fontSize = 12.5.sp, color = Palette.textSecondary,
        )
        if (!open) return@Column
        for (image in seen) ChatImageCard(NamedImage("", image.path), source)
        if (unknown > 0) {
            Text(
                if (unknown == 1) "1 image is not shown: the agent's record does not say which file it is."
                else "$unknown images are not shown: the agent's record does not say which files they are.",
                Modifier.testTag("chat.tool.images.unknown"), fontSize = 12.sp, lineHeight = 16.sp, color = Palette.textSecondary,
            )
        }
    }
}

/** An image of a Chat over the whole window. Two fingers or a double tap make it larger. */
@Composable
internal fun ChatImageViewer(opened: OpenedChatImage, close: () -> Unit) {
    val decoded by produceState<Result<ImageBitmap?>?>(null, opened) { value = Result.success(opened.content.bitmap(LARGE)) }
    Dialog(close, DialogProperties(usePlatformDefaultWidth = false, decorFitsSystemWindows = false)) {
        Surface(Modifier.fillMaxSize(), color = Palette.ground) {
            Column(Modifier.safeDrawingPadding()) {
                Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                    LinkButton("Done", close, Modifier.testTag("chat.viewer.close"))
                    Text(
                        opened.title, Modifier.weight(1f).padding(end = 16.dp).testTag("chat.viewer.title"), fontSize = 16.sp,
                        fontWeight = FontWeight.SemiBold, maxLines = 1, overflow = TextOverflow.MiddleEllipsis, textAlign = TextAlign.Center,
                    )
                }
                Box(Modifier.weight(1f).fillMaxWidth(), contentAlignment = Alignment.Center) {
                    val image = decoded
                    when {
                        image == null -> CircularProgressIndicator()
                        else -> image.getOrNull()?.let { Zoomed(it, opened.title) } ?: Text("Not an image.", color = Palette.textSecondary)
                    }
                }
            }
        }
    }
}

@Composable
private fun Zoomed(image: ImageBitmap, title: String) {
    var zoom by remember { mutableFloatStateOf(1f) }
    var moved by remember { mutableStateOf(Offset.Zero) }
    var size by remember { mutableStateOf(IntSize.Zero) }
    /** The image cannot leave the screen. */
    fun place(to: Offset) {
        val x = size.width * (zoom - 1) / 2
        val y = size.height * (zoom - 1) / 2
        moved = Offset(to.x.coerceIn(-x, x), to.y.coerceIn(-y, y))
    }
    val fingers = rememberTransformableState { by, pan, _ ->
        zoom = (zoom * by).coerceIn(1f, MAX_ZOOM)
        place(moved + pan)
    }
    Image(
        image, title,
        Modifier.fillMaxSize().clipToBounds().onSizeChanged { size = it }.transformable(fingers)
            .pointerInput(image) {
                detectTapGestures(onDoubleTap = {
                    zoom = if (zoom > 1f) 1f else TAP_ZOOM
                    place(Offset.Zero)
                })
            }
            .graphicsLayer(scaleX = zoom, scaleY = zoom, translationX = moved.x, translationY = moved.y)
            .padding(12.dp).testTag("chat.viewer.image"),
        contentScale = ContentScale.Fit,
    )
}

private const val CARD_HEIGHT = 240
private const val CARD_WIDTH = 560
private const val PREVIEW = 1_000
private const val LARGE = 2_048
private const val MAX_ZOOM = 8f
private const val TAP_ZOOM = 3f
