package tech.xdge.muxa.app

import tech.xdge.muxa.app.next.NextModel
import java.util.UUID

/**
 * One [NextModel] per app window, each with its own requests and the host its Settings show. The
 * connections are the app's, one per host, shared by every window (ADR 0109, replacing ADR 0029's
 * connection per window). Models outlive their Activity, so a fold, a resize or a recreation keeps them.
 */
class Windows(private val create: () -> NextModel) {
    val main: NextModel = create()
    private val others = mutableMapOf<String, NextModel>()

    /** Windows with a live Activity, by id. */
    private val shown = mutableSetOf<String>()

    fun model(id: String): NextModel = if (id == MAIN) main else others.getOrPut(id, create)

    /**
     * The window an Activity shows: [requested], else the main one when no Activity shows
     * it, else a new one, as for the system's "new window" action.
     */
    fun claim(requested: String?): String {
        val id = requested ?: if (MAIN in shown) UUID.randomUUID().toString() else MAIN
        shown += id
        return id
    }

    /** The window's Activity is gone. A window the user closed goes; the main one stays for the launcher. */
    fun closed(id: String, finished: Boolean): NextModel? {
        shown -= id
        if (!finished || id == MAIN) return null
        return others.remove(id)
    }

    companion object {
        const val MAIN = "main"
    }
}
