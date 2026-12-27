package tech.xdge.muxa.app.next

import android.content.ContentResolver
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.ImageDecoder
import android.net.Uri
import android.provider.OpenableColumns
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.asImageBitmap
import java.io.ByteArrayOutputStream
import java.nio.ByteBuffer
import java.time.Instant
import kotlin.coroutines.cancellation.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import tech.xdge.muxa.v2.MAX_UPLOAD
import tech.xdge.muxa.v2.MessageImages

/** An image that goes with the next message. */
class PickedImage(val name: String, val data: ByteArray, val thumbnail: ImageBitmap?)

/**
 * Who gets a message with images. A Task has a place for them. A Workspace Bot may not run yet, so
 * its host keeps them until the message goes (ADR 0134).
 */
sealed interface ImageRecipient {
    data class Task(val terminal: String) : ImageRecipient

    /** [host] is a connection's key. */
    data class Bot(val host: String) : ImageRecipient
}

/** The images that go with the next message of a field (ADR 0133). They stay on this device until the user sends. */
class ComposerImages {
    private val list = mutableStateListOf<PickedImage>()
    val picked: List<PickedImage> get() = list

    /** From the first upload until the message went, or did not. */
    var sending by mutableStateOf(false)
        private set

    /** How many adds still read: a send now would leave their images behind. */
    private var reads by mutableIntStateOf(0)
    val reading: Boolean get() = reads > 0

    /** Nothing can be sent now. */
    val busy: Boolean get() = sending || reading
    var error by mutableStateOf<String?>(null)

    /** What is on the host already: another try after a failure uploads nothing twice. */
    private val uploaded = mutableMapOf<PickedImage, Pair<ImageRecipient, String>>()

    suspend fun add(uris: List<Uri>, resolver: ContentResolver) {
        if (sending) return
        error = null
        reads++
        try {
            for (uri in uris) {
                val image = withContext(Dispatchers.IO) { read(uri, resolver, list.size + 1) }
                if (image == null) error = "An image could not be read." else list += image
            }
        } finally {
            reads--
        }
    }

    fun remove(image: PickedImage) {
        if (sending) return
        list -= image
        uploaded -= image
        error = null
    }

    /**
     * Uploads the images, then [deliver]s one message: the text and the names a Bot's host asks for.
     * False when anything failed: then nothing was sent, and the images stay for another try.
     */
    suspend fun send(text: String, to: ImageRecipient, model: NextModel, deliver: suspend (String, List<String>) -> Boolean): Boolean {
        if (busy) return false
        // The field stays as it is: there is nothing to upload.
        if (list.isEmpty()) return deliver(text, emptyList())
        sending = true
        error = null
        try {
            val sent = list.toList()
            val names = sent.map { image ->
                uploaded[image]?.takeIf { it.first == to }?.second ?: run {
                    val name = when (to) {
                        is ImageRecipient.Task -> model.uploadFile(image.data, image.name, to.terminal)
                        is ImageRecipient.Bot -> model.keepImage(image.data, image.name, to.host)
                    }
                    if (name == null) {
                        error = "Not sent. ${image.name} could not be uploaded: ${model.requestError ?: "try again"}"
                        model.requestError = null
                        return false
                    }
                    uploaded[image] = to to name
                    name
                }
            }
            val went = when (to) {
                is ImageRecipient.Task -> deliver(MessageImages.message(text, names), emptyList())
                is ImageRecipient.Bot -> deliver(text, names)
            }
            if (!went) return false
            list -= sent.toSet()
            uploaded.clear()
            return true
        } finally {
            sending = false
        }
    }

    private companion object {
        /** What Claude Code and Codex read as it is, by the type Android finds in the bytes. */
        val READABLE = mapOf("image/png" to "png", "image/jpeg" to "jpg", "image/gif" to "gif", "image/webp" to "webp")
        const val MAX_SIDE = 2048
        const val THUMBNAIL_SIDE = 256
        const val JPEG_QUALITY = 85

        fun read(uri: Uri, resolver: ContentResolver, number: Int): PickedImage? = try {
            resolver.openInputStream(uri)?.use { it.readBytes() }?.let { bytes ->
                val type = BitmapFactory.Options().apply { inJustDecodeBounds = true }
                    .also { BitmapFactory.decodeByteArray(bytes, 0, bytes.size, it) }.outMimeType
                val asIs = READABLE[type]?.takeIf { bytes.size <= MAX_UPLOAD }
                val data = if (asIs != null) bytes else jpeg(decode(bytes, MAX_SIDE))
                PickedImage(
                    MessageImages.name(nameOf(uri, resolver), asIs ?: "jpg", Instant.now(), number), data,
                    decode(data, THUMBNAIL_SIDE).asImageBitmap(),
                )
            }
        } catch (e: CancellationException) {
            throw e
        } catch (_: Exception) {
            // Another app's provider can fail in any way; the field says that the image could not be read.
            null
        }

        fun nameOf(uri: Uri, resolver: ContentResolver): String? =
            resolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { if (it.moveToFirst()) it.getString(0) else null }

        /** Upright, and at most [side] on its longer side. */
        fun decode(bytes: ByteArray, side: Int): Bitmap = ImageDecoder.decodeBitmap(ImageDecoder.createSource(ByteBuffer.wrap(bytes))) { d, info, _ ->
            d.allocator = ImageDecoder.ALLOCATOR_SOFTWARE
            val scale = side.toFloat() / maxOf(info.size.width, info.size.height)
            if (scale < 1) d.setTargetSize(maxOf(1, (info.size.width * scale).toInt()), maxOf(1, (info.size.height * scale).toInt()))
        }

        fun jpeg(bitmap: Bitmap): ByteArray =
            ByteArrayOutputStream().also { bitmap.compress(Bitmap.CompressFormat.JPEG, JPEG_QUALITY, it) }.toByteArray()
    }
}
