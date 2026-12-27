//! How much the user stepped in (ADR 0127), counted from the Threads.

use muxa_protocol::v2::{ThreadRecord, ThreadTask, WorkStats};

const DAY: u64 = 24 * 60 * 60;
/// What the user writes or decides in a Thread.
const INTERVENTIONS: [&str; 5] = [
    "message",
    "reply",
    "plan-approved",
    "plan-stopped",
    "approved",
];

/// Pure. Leaves out the Tasks from before the host counted, and each Thread
/// that has one.
pub(crate) fn count(list: &[ThreadRecord], days: u32, now: u64) -> WorkStats {
    let since = now.saturating_sub(u64::from(days) * DAY);
    let mut stats = WorkStats {
        days,
        ..WorkStats::default()
    };
    for r in list {
        let tasks = &r.thread.tasks;
        // The last entry about a closed Task is its end.
        let ended = |t: &ThreadTask| {
            let mut log = r.log.iter().rev();
            log.find(|e| e.terminal.as_deref() == Some(t.terminal.as_str()))
                .map_or(0, |e| e.at)
        };
        for t in tasks.iter().filter(|t| t.closed && ended(t) >= since) {
            let Some(opened) = t.opened else { continue };
            stats.tasks += 1;
            stats.unopened += u32::from(!opened);
            stats.by_bot += u32::from(t.by_bot);
        }
        let counted = !tasks.is_empty() && tasks.iter().all(|t| t.opened.is_some());
        let last = r.log.last().map_or(0, |e| e.at);
        if r.thread.done && counted && last >= since {
            stats.threads += 1;
            let said = r.log.iter();
            let said = said.filter(|e| INTERVENTIONS.contains(&e.kind.as_str()));
            stats.interventions += u32::try_from(said.count()).unwrap_or(u32::MAX);
        }
    }
    stats
}

#[cfg(test)]
mod tests {
    use muxa_protocol::v2::{Thread, ThreadEntry};

    use super::*;

    fn record(
        tasks: &[(&str, Option<bool>, bool)],
        log: &[(&str, Option<&str>, u64)],
    ) -> ThreadRecord {
        ThreadRecord {
            outputs: Vec::new(),
            thread: Thread {
                id: "th1".into(),
                workspace: None,
                project: None,
                agent: None,
                title: "Login".into(),
                created: 1,
                done: true,
                tasks: tasks
                    .iter()
                    .map(|&(terminal, opened, by_bot)| ThreadTask {
                        branch: None,
                        terminal: terminal.into(),
                        title: "Login".into(),
                        dir: None,
                        closed: true,
                        by_bot,
                        opened,
                    })
                    .collect(),
                plan: None,
            },
            log: log
                .iter()
                .map(|&(kind, terminal, at)| ThreadEntry {
                    at,
                    kind: kind.into(),
                    text: None,
                    terminal: terminal.map(str::to_owned),
                })
                .collect(),
        }
    }

    #[test]
    fn it_counts_the_closed_tasks_of_the_period() {
        let now = 100 * DAY;
        let recent = record(
            &[("a", Some(false), true), ("b", Some(true), false)],
            &[
                ("message", None, now - 50),
                ("task", Some("a"), now - 40),
                ("review", Some("a"), now - 30),
                ("reply", Some("a"), now - 20),
                ("approved", Some("a"), now - 10),
                ("closed", Some("b"), now),
            ],
        );
        let old = record(
            &[("c", Some(false), true)],
            &[("closed", Some("c"), now - 31 * DAY)],
        );
        let before = record(&[("d", None, false)], &[("approved", Some("d"), now)]);
        let expected = WorkStats {
            days: 30,
            tasks: 2,
            unopened: 1,
            by_bot: 1,
            threads: 1,
            interventions: 3,
        };
        assert_eq!(count(&[recent, old, before], 30, now), expected);
    }
}
