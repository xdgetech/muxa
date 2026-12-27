package tech.xdge.muxa.v2

import kotlinx.serialization.Serializable

/**
 * The Workspace Bot's plan for a Thread (ADR 0125). [state] is `proposed`, `active`, `asking`,
 * `stopped` or `done`, or one a newer host added; [revision] names the plan the user saw.
 */
@Serializable
data class ThreadPlan(
    val state: String,
    val revision: Int,
    val summary: String? = null,
    val steps: List<PlanStep>,
    /** Why it asks or stopped. */
    val why: String? = null,
    val report: String? = null,
) {
    /** The host starts or may start steps of it. */
    val isOpen: Boolean get() = state in OPEN

    private companion object {
        val OPEN = setOf("proposed", "active", "asking")
    }
}

/** [state] is `waiting`, `working`, `review`, `failed`, `user` or `accepted`. */
@Serializable
data class PlanStep(
    val id: String,
    val title: String,
    val goal: String,
    val place: PlanPlace,
    /** The steps that must be accepted first. */
    val after: List<String> = emptyList(),
    /** Files of the Bot that go to the step's Task (ADR 0134). */
    val images: List<String> = emptyList(),
    /** The agent it starts on; null: the Thread's, else the Workspace's (ADR 0137). */
    val agent: String? = null,
    val state: String = "waiting",
    /** The step's Task; a restart changes it. */
    val terminal: String? = null,
    val report: StepReport? = null,
    /** Why the Bot accepted it. */
    val accepted: String? = null,
)

/** Where a step works: `branch`, `read` or `all-read`. */
@Serializable
data class PlanPlace(val kind: String, val repo: String? = null, val branch: String? = null, val base: String? = null)

/** The Task's review, or why the step failed. */
@Serializable
data class StepReport(val note: String)
