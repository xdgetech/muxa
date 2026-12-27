package tech.xdge.muxa.app.next

import android.content.ClipData
import android.content.ContentResolver
import android.net.Uri
import android.text.format.Formatter
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.PickVisualMediaRequest
import androidx.activity.result.contract.ActivityResultContracts
import androidx.activity.result.contract.ActivityResultContracts.PickVisualMedia
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.content.ReceiveContentListener
import androidx.compose.foundation.content.contentReceiver
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.launch
import tech.xdge.muxa.app.ui.Icons
import tech.xdge.muxa.app.ui.Palette
import tech.xdge.muxa.app.ui.Theme
import tech.xdge.muxa.v2.MessageImages

/** The files over a message field, each with a button that takes it out, and why they did not go. */
@Composable
fun ImageStrip(images: ComposerImages) {
    if (images.picked.isNotEmpty() || images.reading) {
        Row(
            Modifier.horizontalScroll(rememberScrollState()), horizontalArrangement = Arrangement.spacedBy(8.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            images.picked.forEachIndexed { n, image -> Tile(images, image, n) }
            if (images.busy) Text(if (images.sending) "Sending…" else "Reading…", fontSize = 13.sp, color = Palette.textSecondary)
        }
    }
    images.error?.let { Text(it, Modifier.testTag("image.error"), fontSize = 13.sp, color = Theme.failure) }
}

@Composable
private fun Tile(images: ComposerImages, image: PickedImage, n: Int) {
    val shape = RoundedCornerShape(8.dp)
    Box {
        val tile = Modifier.padding(top = 6.dp, end = 6.dp).clip(shape).background(Palette.raised)
            .border(1.dp, Palette.border, shape).alpha(if (images.sending) 0.5f else 1f).testTag("image.$n")
        if (image.thumbnail != null) Image(image.thumbnail, image.name, tile.size(72.dp), contentScale = ContentScale.Crop) else FileTile(image, tile)
        // A finger's size, with the mark over the thumbnail's corner.
        Box(
            Modifier.align(Alignment.TopEnd).size(48.dp)
                .clickable(enabled = !images.sending, role = Role.Button, onClickLabel = "Remove") { images.remove(image) }
                .testTag("image.remove.$n"),
            contentAlignment = Alignment.TopEnd,
        ) {
            Box(Modifier.size(22.dp).background(Palette.raised, CircleShape), contentAlignment = Alignment.Center) {
                Icon(Icons.close, "Remove ${image.name}", Modifier.size(14.dp), tint = Palette.text)
            }
        }
    }
}

@Composable
private fun FileTile(file: PickedImage, tile: Modifier) {
    val size = Formatter.formatShortFileSize(LocalContext.current, file.data.size.toLong())
    // Room at the end for the remove button.
    Row(
        tile.height(72.dp).widthIn(max = 240.dp).padding(start = 12.dp, end = 28.dp).semantics(mergeDescendants = true) {},
        horizontalArrangement = Arrangement.spacedBy(10.dp), verticalAlignment = Alignment.CenterVertically,
    ) {
        Icon(Icons.document, null, tint = Palette.textSecondary)
        Column {
            // The end has the extension.
            Text(file.name, fontSize = 13.sp, color = Palette.text, maxLines = 1, overflow = TextOverflow.MiddleEllipsis)
            Text(size, fontSize = 12.sp, color = Palette.textTertiary)
        }
    }
}

/** Picks images or files for the next message in Android's own pickers, which need no permission. */
@Composable
fun ImageButton(images: ComposerImages, refusal: (List<String>) -> String?) {
    val resolver = LocalContext.current.contentResolver
    val scope = rememberCoroutineScope()
    var menu by remember { mutableStateOf(false) }
    val add = { uris: List<Uri> ->
        scope.launch { images.add(uris, resolver, refusal) }
        Unit
    }
    val photos = rememberLauncherForActivityResult(ActivityResultContracts.PickMultipleVisualMedia(), add)
    val files = rememberLauncherForActivityResult(ActivityResultContracts.OpenMultipleDocuments(), add)
    Box(
        Modifier.size(48.dp).clip(CircleShape)
            .clickable(enabled = !images.sending, role = Role.Button) { menu = true }
            .testTag("image.add"),
        contentAlignment = Alignment.Center,
    ) {
        Icon(Icons.upload, "Attach", tint = Palette.textSecondary)
        DropdownMenu(menu, { menu = false }) {
            DropdownMenuItem({ Text("Photos") }, {
                menu = false
                photos.launch(PickVisualMediaRequest(PickVisualMedia.ImageOnly))
            }, Modifier.testTag("image.add.photos"))
            DropdownMenuItem({ Text("Files") }, {
                menu = false
                files.launch(arrayOf("*/*"))
            }, Modifier.testTag("image.add.files"))
        }
    }
}

/**
 * An image or a file pasted, sent by the keyboard or dropped on the field goes into [images]; text
 * pastes as before. What [refusal] names is not added, and the user reads why.
 */
@OptIn(ExperimentalFoundationApi::class)
@Composable
fun Modifier.receivesImages(images: ComposerImages, refusal: (List<String>) -> String?): Modifier {
    val resolver = LocalContext.current.contentResolver
    val scope = rememberCoroutineScope()
    val refuses by rememberUpdatedState(refusal)
    val listener = remember(images) {
        ReceiveContentListener { content ->
            val clip = content.clipEntry.clipData
            val uris = clip.items.mapNotNull { it.uri }.filter { it.scheme == ContentResolver.SCHEME_CONTENT }
            if (uris.isEmpty() || !MessageImages.wins(clip.items.mapNotNull { it.text }.joinToString("\n"))) {
                content
            } else {
                // Holds the content: a keyboard's image can be read only as long as it lives.
                // At once, so that no send comes between the paste and the read.
                scope.launch(start = CoroutineStart.UNDISPATCHED) { content.let { images.add(uris, resolver, refuses) } }
                null
            }
        }
    }
    return contentReceiver(listener)
}

private val ClipData.items: List<ClipData.Item> get() = List(itemCount, ::getItemAt)
