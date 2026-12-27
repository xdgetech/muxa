package tech.xdge.muxa.app.next

import android.content.ClipData
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.PickVisualMediaRequest
import androidx.activity.result.contract.ActivityResultContracts
import androidx.activity.result.contract.ActivityResultContracts.PickVisualMedia
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.content.MediaType
import androidx.compose.foundation.content.ReceiveContentListener
import androidx.compose.foundation.content.contentReceiver
import androidx.compose.foundation.content.hasMediaType
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.launch
import tech.xdge.muxa.app.ui.Icons
import tech.xdge.muxa.app.ui.Palette
import tech.xdge.muxa.app.ui.Theme
import tech.xdge.muxa.v2.MessageImages

/** What a Bot's field says: the Task that would need the image does not exist yet (ADR 0133). */
const val BOT_TAKES_NO_IMAGES = "The Bot cannot take an image yet. Open a Task and add it to that Task's Chat."

/** The images over a message field, each with a button that takes it out, and why they did not go. */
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
        val tile = Modifier.padding(top = 6.dp, end = 6.dp).size(72.dp).clip(shape).background(Palette.raised)
            .border(1.dp, Palette.border, shape).alpha(if (images.sending) 0.5f else 1f).testTag("image.$n")
        if (image.thumbnail != null) Image(image.thumbnail, image.name, tile, contentScale = ContentScale.Crop)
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

/** Picks images for the next message in Android's own picker, which needs no permission. */
@Composable
fun ImageButton(images: ComposerImages) {
    val resolver = LocalContext.current.contentResolver
    val scope = rememberCoroutineScope()
    val pick = rememberLauncherForActivityResult(ActivityResultContracts.PickMultipleVisualMedia()) { uris ->
        scope.launch { images.add(uris, resolver) }
    }
    Box(
        Modifier.size(48.dp).clip(CircleShape)
            .clickable(enabled = !images.sending, role = Role.Button) { pick.launch(PickVisualMediaRequest(PickVisualMedia.ImageOnly)) }
            .testTag("image.add"),
        contentAlignment = Alignment.Center,
    ) { Icon(Icons.image, "Add Image", tint = Palette.textSecondary) }
}

/**
 * An image pasted, sent by the keyboard or dropped on the field goes into [images]; text pastes as
 * before. With a [refusal], the user reads it and nothing is added.
 */
@OptIn(ExperimentalFoundationApi::class)
@Composable
fun Modifier.receivesImages(images: ComposerImages, refusal: String?): Modifier {
    val resolver = LocalContext.current.contentResolver
    val scope = rememberCoroutineScope()
    val listener = remember(images, refusal) {
        ReceiveContentListener { content ->
            val clip = content.clipEntry.clipData
            val uris = clip.items.mapNotNull { it.uri }
            when {
                uris.isEmpty() || !MessageImages.wins(clip.items.mapNotNull { it.text }.joinToString("\n")) -> content
                !content.hasMediaType(MediaType.Image) -> content.also { images.error = "Only images go with a message." }
                else -> {
                    if (refusal != null) images.error = refusal
                    // Holds the content: a keyboard's image can be read only as long as it lives.
                    // At once, so that no send comes between the paste and the read.
                    else scope.launch(start = CoroutineStart.UNDISPATCHED) { content.let { images.add(uris, resolver) } }
                    null
                }
            }
        }
    }
    return contentReceiver(listener)
}

private val ClipData.items: List<ClipData.Item> get() = List(itemCount, ::getItemAt)
