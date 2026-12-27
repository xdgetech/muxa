package tech.xdge.muxa.app.next

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.launch
import tech.xdge.muxa.app.ui.Palette
import tech.xdge.muxa.app.ui.PrimaryButton
import tech.xdge.muxa.app.ui.SecondaryButton
import tech.xdge.muxa.app.ui.Theme
import tech.xdge.muxa.v2.InboxItem
import tech.xdge.muxa.v2.PlanStep
import tech.xdge.muxa.v2.ThreadPlan
import tech.xdge.muxa.v2.WorkThread

/** The button that lets it go on; null when it does not wait for the user. */
val ThreadPlan.answer: String?
    get() = when (state) {
        "proposed" -> "Approve Plan"
        "asking" -> "Continue"
        else -> null
    }

private val ThreadPlan.stateTitle: String
    get() = when (state) {
        "proposed" -> "Waits for your approval"
        "active" -> "Running"
        "asking" -> "Asks you"
        "stopped" -> "Stopped"
        "done" -> "All steps accepted"
        else -> state
    }

private val PlanStep.stateTitle: String
    get() = when (state) {
        "review" -> "Bot reviews"
        "user" -> "your review"
        else -> state
    }

private val PlanStep.color: Color
    @Composable get() = when (state) {
        "working", "review" -> TaskState.WORKING.color
        "failed" -> Theme.failure
        "user" -> TaskState.NEEDS_YOU.color
        "accepted" -> TaskState.DONE.color
        else -> Palette.textTertiary
    }

private val PlanStep.placeTitle: String
    get() = place.repo?.let { repo -> place.branch?.let { "$repo · $it" } ?: "reads $repo" } ?: "reads every repo"

/** A Thread's plan (ADR 0125): why it waits, and its steps, each with its goal when tapped. */
@Composable
fun PlanSteps(plan: ThreadPlan) {
    Text(plan.stateTitle, Modifier.testTag("plan.state"), fontSize = 13.sp, color = Palette.textSecondary)
    plan.why?.let { PlanText(it) }
    plan.summary?.let { PlanText(it) }
    plan.steps.forEachIndexed { i, s -> StepRow(i + 1, s, plan) }
}

@Composable
private fun StepRow(number: Int, s: PlanStep, plan: ThreadPlan) {
    var open by remember(s.id) { mutableStateOf(false) }
    val after = plan.steps.filter { it.id in s.after }.joinToString { it.title }
    Row(
        Modifier.fillMaxWidth().clickable { open = !open }.heightIn(min = 48.dp).testTag("plan.step.${s.id}"),
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        Text("$number.", color = Palette.textTertiary)
        Column(Modifier.weight(1f)) {
            Text(s.title)
            Text(if (after.isEmpty()) s.placeTitle else "${s.placeTitle} · after $after", fontSize = 12.sp, color = Palette.textTertiary)
        }
        Text(s.stateTitle, fontSize = 12.5.sp, color = s.color)
    }
    if (!open) return
    PlanText(s.goal, Modifier.testTag("plan.goal.${s.id}"))
    s.report?.note?.takeIf { it.isNotEmpty() }?.let { Said("Report", it) }
    s.accepted?.let { Said("Accepted", it) }
}

@Composable
private fun Said(title: String, text: String) {
    Column {
        Text(title, fontSize = 12.sp, color = Palette.textTertiary)
        PlanText(text)
    }
}

@Composable
private fun PlanText(text: String, modifier: Modifier = Modifier) = MarkdownText(text, modifier, fontSize = 14.sp, lineBreaks = true)

/** The plan in its Thread, with the buttons that answer it. [answers] is false when the plan's item has that button. */
@Composable
fun PlanBox(model: NextModel, thread: WorkThread, plan: ThreadPlan, answers: Boolean) {
    val scope = rememberCoroutineScope()
    ItemBox("Plan", Modifier) {
        PlanSteps(plan)
        if (plan.isOpen) {
            Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                plan.answer?.takeIf { answers }?.let { PrimaryButton(it, { scope.launch { model.approvePlan(thread) } }, Modifier.testTag("plan.approve")) }
                SecondaryButton("Stop Plan", { scope.launch { model.stopPlan(thread.id) } }, Modifier.testTag("plan.stop"))
            }
        }
    }
}

/** The plan behind an Inbox item; the item's own buttons answer it. */
@Composable
fun ItemPlan(model: NextModel, item: InboxItem) {
    val thread = item.thread?.let(model::threadById) ?: return
    val plan = thread.plan ?: return
    ItemBox("Plan", Modifier) {
        PlanSteps(plan)
        SecondaryButton("Show Thread", { model.openThread = thread.id }, Modifier.testTag("detail.plan.thread"))
    }
}
