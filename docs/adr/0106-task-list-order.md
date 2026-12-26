# 0106: Task lists show Needs you, then Recent, then the newest change

Status: accepted (2026-11-29). Amended by ADR 0127: on iOS and Android, Work replaces the Task list.

## Context

- The user: "on ipad, task list is not ordered in a nice way. when im actively working on several tasks, it's hard to switch around because after it becomes done, it just goes back to the done list somewhere and i need to find."
- The iPad sidebar groups Tasks by state (Needs you, Done, Working, Idle, Paused). Inside a group the order is the server's terminal order, which is about start order. A Task that becomes Done moves to another group, at its start position.
- The iPhone and the Mac group by Workspace. Android uses its own state order (Working before Done). No two clients share the sort.
- Protocol v2's `Terminal` has no times. The backend already reads herdr-core's `status_ms` into `TerminalInfo.status_since_ms` (ADR 0105), and the server drops it. Nothing records when the user opens a Task.

## Decision

1. **Every Task list has the same three parts, in this order:**
   1. **Needs you:** Tasks whose agent reports `blocked` or `waiting`. Urgency wins over recency.
   2. **Recent:** the Tasks the user opened in the last 8 hours, at most 5, the last opened first. A Task stays here while its state changes.
   3. **The rest**, newest state change first.
   A Task appears only once. Needs you takes it before Recent.
2. **Recent moves only by the user's own action.** It is ordered by when the user opened a Task, not by state changes, so its rows do not jump under the finger.
3. **Grouping below Recent follows each layout:** by state on the tablets (iPad, Android tablet), by Workspace on the phones and the Mac Focus sidebar (ADR 0063, 0073). Inside each group, the newest state change comes first. A Task without a time comes after the ones with a time, in the server's order.
   - On the Mac and the phones, the Workspace › repo › No repo tree stays complete: a Recent Task also stays in its repo, so the tree still shows all the work in each place. Each Needs you and Recent row names its Workspace and repo. Needs you stays listed once, on top only, as today.
   - On the tablets, a Task in Recent leaves its state group: the Recent row shows the state.
4. **Two optional fields on `Terminal`:**
   - `state_since_ms`: when the reported state last changed, from herdr-core's `status_ms`. A paused Task carries `paused_at` in ms. Absent when the agent reported nothing (invariant 6).
   - `opened_ms`: when a client last told the host that the user opened the Task.
5. **A new request, `opened { id }`.** An app sends it when the user picks a Task: the tablet sidebar, the phone's Task screen, the Mac's Focus. The server records the time and sends `changed` with the Terminal to every watching session, so all devices show the same Recent.
6. **The server keeps `opened_ms` in memory**, shared by all sessions. A daemon restart clears Recent. For an 8-hour view this is acceptable, and the server stays free of files.
7. **The rule lives in one pure function per language:** `TaskOrder` in `MuxaV2` (the iOS and Mac apps) and in Android's `:v2`, each with unit tests. The window (8 h) and the cap (5) are constants there.
8. **Next and Previous Task on the Mac (⌃Tab, ⌃⇧Tab)** walk the sidebar's order, paused Tasks included.
9. **Android's state order matches the Apple apps:** Needs you, Done, Working, Idle, Paused.

## Consequences

- A Task the user works on stays near the top while its agent goes from Working to Done and back.
- A Task that just became Done is at the top of Done.
- The phone, tablet and Mac lists agree on what is on top.
- Each app sends one small request per Task it opens.
- The host learns nothing new about the user beyond which Task they opened, and only in memory.

## Alternatives not taken

- **Only newest change first inside each state group:** a Task still jumps to another group when its state changes, which is the user's complaint. It is kept as the rule below Recent.
- **Recent by any activity (opened or state change):** rows would move whenever an agent changes state, while the user reaches for them.
- **Pin a Task to the top:** manual work for short-lived Tasks. The Inbox already has the user's own order for items.
- **A most-recently-used switcher key (like ⌘Tab):** a new gesture to learn. Next and Previous Task in the sidebar order cover the Mac. An iPad key can follow.
- **A file for `opened_ms` on the host:** survives a restart, but adds a file and a Host call for a view that looks back 8 hours.
- **Keep the last-opened time on each device:** each device would show a different Recent.
