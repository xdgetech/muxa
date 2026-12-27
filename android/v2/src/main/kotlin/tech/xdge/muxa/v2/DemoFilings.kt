package tech.xdge.muxa.v2

/**
 * The demo's messages without a place (ADR 0128): a fixed rule in place of the model. A name in the
 * text is the place, "somewhere" asks, and anything else goes to the first Workspace.
 */
internal class DemoFilings {
    var list = emptyList<Filing>()
        private set
    private var count = 0

    fun add(text: String, images: List<String>, at: Long): Filing = Filing("m${++count}", at, "finding", text, images).also { list += it }

    fun edit(id: String, change: (Filing) -> Filing): Filing? {
        list = list.map { if (it.id == id) change(it) else it }
        return list.firstOrNull { it.id == id }
    }

    fun drop(id: String?) {
        list = list.filter { it.id != id }
    }

    companion object {
        /** The place; null when the user picks. */
        fun place(text: String, all: List<Workspace>): FilingPlace? {
            val words = text.lowercase().split(Regex("[^\\p{L}\\p{N}]+")).toSet()
            if ("somewhere" in words) return null
            for (w in all) {
                w.projects.firstOrNull { it.name.lowercase() in words }?.let { return FilingPlace(w.name, it.name) }
            }
            return (all.firstOrNull { it.name.lowercase() in words } ?: all.firstOrNull())?.let { FilingPlace(it.name) }
        }
    }
}
