package tech.xdge.muxa.app.next

/**
 * Ids across several hosts (ADR 0109): every wire id is local to its host, so the app qualifies it with the
 * host's ordinal in this process. Ordinal 0 keeps the bare id, so one host looks as it did before.
 */
object HostIds {
    fun qualify(id: String, ordinal: Int): String = if (ordinal == 0) id else "$id$SEPARATOR$ordinal"

    /** The bare id and its host's ordinal. */
    fun split(qualified: String): Pair<String, Int> {
        val at = qualified.lastIndexOf(SEPARATOR)
        val ordinal = if (at < 0) null else qualified.substring(at + 1).toIntOrNull()
        return if (at < 0 || ordinal == null) qualified to 0 else qualified.substring(0, at) to ordinal
    }

    fun ordinalOf(qualified: String): Int = split(qualified).second

    private const val SEPARATOR = '@'
}

/**
 * The merged Inbox (ADR 0109 §7): each host keeps its own order, and the device's order interleaves them.
 * Items the device order does not know yet go on top.
 */
object InboxMerge {
    /**
     * A k-way merge of [lists], given in host order: the next item is the head with the smallest index in
     * [order]; ties go to the earlier host. Each host's own order is kept.
     */
    fun <T> merge(lists: List<List<T>>, order: List<String>, key: (T) -> String): List<T> {
        val index = order.withIndex().associate { (i, k) -> k to i }
        val heads = IntArray(lists.size)
        val out = ArrayList<T>(lists.sumOf { it.size })
        while (true) {
            var best = -1
            var bestIndex = Int.MAX_VALUE
            for (h in lists.indices) {
                val head = lists[h].getOrNull(heads[h]) ?: continue
                val at = index[key(head)] ?: -1
                if (best < 0 || at < bestIndex) {
                    best = h
                    bestIndex = at
                }
            }
            if (best < 0) return out
            out += lists[best][heads[best]]
            heads[best] += 1
        }
    }

    /** [keys] with the item at [from] moved to [to]. */
    fun moved(keys: List<String>, from: Int, to: Int): List<String> {
        if (from !in keys.indices) return keys
        val list = keys.toMutableList()
        list.add(to.coerceIn(0, list.size - 1), list.removeAt(from))
        return list
    }

    /** Where [key] stands among the keys of its own host in [keys], for `inbox-move`. */
    fun hostIndex(keys: List<String>, key: String, sameHost: (String) -> Boolean): Int =
        keys.filter(sameHost).indexOf(key)
}
