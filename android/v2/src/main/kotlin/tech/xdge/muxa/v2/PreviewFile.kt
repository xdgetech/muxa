package tech.xdge.muxa.v2

/** A file of a Task to read from its Inbox item (ADR 0122). */
data class PreviewFile(val kind: ReaderKind, val scope: DiffScope, val entry: ReaderEntry) {
    companion object {
        /**
         * The files the agent named, in its order, then the changes not named:
         * uncommitted first, then the branch's. Outside a repo there are no
         * changes, so its documents and images follow. A named file the Reader
         * does not list is left out.
         */
        fun pick(named: List<String>, docs: ReaderList?, changes: ReaderList?, images: ReaderList?): List<PreviewFile> {
            fun all(kind: ReaderKind, entries: List<ReaderEntry>?, scope: DiffScope = DiffScope.UNCOMMITTED) =
                entries.orEmpty().map { PreviewFile(kind, scope, it) }
            val read = all(ReaderKind.DOCS, docs?.entries?.filterNot { it.path.startsWith(".muxa/") }) + all(ReaderKind.IMAGES, images?.entries)
            val changed = all(ReaderKind.CHANGES, changes?.entries) + all(ReaderKind.CHANGES, changes?.branch?.entries, DiffScope.BRANCH)
            // A named document or image shows itself, not its diff.
            val first = named.mapNotNull { path -> (read + changed).firstOrNull { it.entry.path == path } }
            return (first + if (docs?.root == null) read else changed).distinctBy { it.entry.path }
        }
    }
}
