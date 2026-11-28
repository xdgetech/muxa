import MuxaV2

/// What Focus lists on the Mac: a Bot's talks, runs and members stay on its
/// page (ADR 0086), so Focus leaves them out.
extension NextModel {
    var focusTasks: [Terminal] { (liveTasks + pausedTasks).filter { !$0.belongsToBot } }
    /// The newest state change first (ADR 0106).
    var focusNeedsYou: [Terminal] { TaskOrder.newestFirst(needsYou.filter { !$0.belongsToBot }) }
    var focusOthers: [Terminal] { otherTerminals.filter { !$0.belongsToBot } }

    /// Every Task list's parts (ADR 0106): Needs you, Recent, then the rest.
    var focusOrder: TaskOrder.Parts {
        let urgent = Set(focusNeedsYou.map(\.id))
        return TaskOrder.parts(focusTasks, nowMs: TaskOrder.nowMs()) { t in
            urgent.contains(t.id) || taskState(t) == .needsYou
        }
    }
}
