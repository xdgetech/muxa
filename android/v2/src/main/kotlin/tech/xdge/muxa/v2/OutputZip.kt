package tech.xdge.muxa.v2

import java.io.File
import java.text.Normalizer
import java.util.zip.ZipEntry
import java.util.zip.ZipOutputStream
import kotlin.coroutines.cancellation.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.withContext

/**
 * All files of a Thread's outputs as one zip (ADR 0139): a folder for each Task, with the files'
 * own paths in it, so a page still finds its images. Swift's `OutputZip` makes the same names.
 */
class OutputZip(title: String, tasks: List<ThreadTask>, outputs: List<TaskOutputs>) {
    /** [path] is as the review names it, [inside] its path in the zip. */
    data class Entry(val terminal: String, val path: String, val inside: String)

    /** A file that is not in the zip. */
    data class Missing(val path: String, val reason: String)

    /** [saved] is 0 when no zip was written. */
    data class Written(val saved: Int, val missing: List<Missing>)

    /** The zip's file name, from the Thread's title. */
    val name: String = fileName(title, "Outputs") + ".zip"
    val entries: List<Entry>

    /** Files whose path could leave the folder where the zip unpacks. */
    val refused: List<Missing>

    init {
        val entries = mutableListOf<Entry>()
        val refused = mutableListOf<Missing>()
        val folders = mutableSetOf<String>()
        for (o in outputs.filter { it.files.isNotEmpty() }) {
            val task = tasks.firstOrNull { it.terminal == o.terminal }?.title.orEmpty()
            val folder = free(fileName(task, "Task"), folders)
            val paths = mutableSetOf<String>()
            val names = mutableSetOf<String>()
            for (file in o.files) {
                val path = plain(file)
                if (path == null) {
                    refused += Missing(file, "Its path is not safe in a ZIP.")
                } else if (paths.add(path)) { // `./a.md` and `a.md` are one file.
                    entries += Entry(o.terminal, file, "$folder/${free(path, names)}")
                }
            }
        }
        this.entries = entries
        this.refused = refused
    }

    /**
     * Reads the files one by one into a zip at [file]. A file that cannot be read is in
     * `missing`, and the others are saved. It throws when the disk fails or the caller is
     * cancelled, and then leaves no file. [progress] gets the number of files done.
     */
    suspend fun write(file: File, read: suspend (Entry) -> ReaderContent, progress: (Int) -> Unit = {}): Written {
        val missing = refused.toMutableList()
        var saved = 0
        try {
            val zip = withContext(Dispatchers.IO) { ZipOutputStream(file.outputStream().buffered()) }
            zip.use {
                entries.forEachIndexed { n, entry ->
                    currentCoroutineContext().ensureActive()
                    progress(n)
                    val content = try {
                        read(entry)
                    } catch (e: CancellationException) {
                        throw e
                    } catch (e: Exception) {
                        currentCoroutineContext().ensureActive()
                        missing += Missing(entry.path, e.message ?: "The file could not be read.")
                        return@forEachIndexed
                    }
                    val data = content.fileBytes
                    if (data == null) {
                        missing += Missing(entry.path, "The host did not send this binary file. Update muxa on the host.")
                        return@forEachIndexed
                    }
                    withContext(Dispatchers.IO) {
                        val header = ZipEntry(entry.inside)
                        content.mtime?.let { header.time = it * 1000 }
                        zip.putNextEntry(header)
                        zip.write(data)
                        zip.closeEntry()
                    }
                    saved++
                }
                withContext(Dispatchers.IO) { zip.finish() }
            }
        } catch (e: Throwable) {
            file.delete()
            throw e
        }
        if (saved == 0) file.delete()
        return Written(saved, missing)
    }

    companion object {
        /** The path without `.` parts; null when it is absolute, goes up, or a system could read it in another way. */
        internal fun plain(path: String): String? {
            if (path.startsWith('/') || path.any { it == '\\' || it.isISOControl() }) return null
            val parts = path.split('/').filter { it.isNotEmpty() && it != "." }
            return if (parts.isEmpty() || ".." in parts) null else parts.joinToString("/")
        }

        /** A title as a file name that every system takes. */
        internal fun fileName(title: String, fallback: String): String {
            val plain = title.map { if (it.isISOControl()) ' ' else if (it in "/\\:*?\"<>|") '-' else it }.joinToString("")
            var text = plain.split(' ').filter { it.isNotEmpty() }.joinToString(" ")
            // A file system takes 255 bytes; this leaves room for a number and `.zip`.
            while (text.toByteArray().size > 200) text = text.substring(0, text.offsetByCodePoints(text.length, -1))
            // A leading dot hides the file, and Windows drops a trailing one.
            return text.trim(' ', '.').ifEmpty { fallback }
        }

        /** [path], or `a 2.png` when [used] has it: macOS and Windows see `A.png` and `a.png` as one file. */
        private fun free(path: String, used: MutableSet<String>): String {
            val start = path.lastIndexOf('/') + 1
            val dot = path.lastIndexOf('.').takeIf { it > start } ?: path.length
            var name = path
            var n = 2
            while (!used.add(Normalizer.normalize(name, Normalizer.Form.NFC).lowercase())) {
                name = "${path.substring(0, dot)} $n${path.substring(dot)}"
                n++
            }
            return name
        }
    }
}
