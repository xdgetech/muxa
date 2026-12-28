use super::*;

/// The talks with a clock that only the test moves.
struct Clock {
    talks: Talks,
    now: Instant,
}

impl Clock {
    fn new() -> Self {
        Clock {
            talks: Talks::default(),
            now: Instant::now(),
        }
    }

    fn say(&mut self, project: &str, busy: bool) -> u64 {
        let place = Place::new(Some(project), None);
        self.talks.said(place, busy, self.now)
    }

    fn reports(&mut self, states: &[Report]) {
        for r in states {
            self.talks.reported(*r, self.now);
        }
    }

    fn after(&mut self, time: Duration) {
        self.now += time;
        self.talks.tick(self.now);
    }

    fn shown(&self) -> Vec<String> {
        let row = |t: BotTalk| format!("{} {}", t.project.unwrap_or_default(), t.state);
        self.talks.list().into_iter().map(row).collect()
    }
}

use Report::{TurnEnded, Waiting, Working};

#[test]
fn an_answer_is_unread_until_the_user_opens_its_place() {
    let mut c = Clock::new();
    c.say("A", false);
    assert_eq!(c.shown(), ["A working"], "before the Bot reports");
    // The end of the turn before, reported late.
    c.reports(&[TurnEnded]);
    assert_eq!(c.shown(), ["A working"]);
    c.reports(&[Working]);
    assert_eq!(c.shown(), ["A working"]);
    c.reports(&[TurnEnded, TurnEnded]);
    assert_eq!(c.shown(), ["A unread"]);
    c.talks.read(&Place::new(Some("B"), None));
    assert_eq!(c.shown(), ["A unread"], "another Project was opened");
    c.talks.read(&Place::new(Some("A"), None));
    assert!(c.shown().is_empty());
}

#[test]
fn a_bot_at_a_menu_waits_for_the_user_where_they_wrote() {
    let mut c = Clock::new();
    c.say("A", false);
    c.reports(&[Working, Waiting]);
    assert_eq!(c.shown(), ["A waiting"]);
    c.reports(&[Working]);
    assert_eq!(c.shown(), ["A working"]);
    c.reports(&[TurnEnded]);
    assert_eq!(c.shown(), ["A unread"]);
}

#[test]
fn messages_from_two_projects_are_answered_in_turn() {
    let mut c = Clock::new();
    c.say("A", false);
    c.reports(&[Working]);
    c.say("B", true);
    assert_eq!(c.shown(), ["A working", "B queued"]);
    c.reports(&[TurnEnded]);
    assert_eq!(c.shown(), ["B queued", "A unread"]);
    c.reports(&[Working]);
    assert_eq!(c.shown(), ["B working", "A unread"]);
    c.reports(&[TurnEnded]);
    assert_eq!(c.shown(), ["A unread", "B unread"]);
}

#[test]
fn two_messages_before_the_bot_reports_are_two_turns() {
    let mut c = Clock::new();
    c.say("A", false);
    c.say("B", false);
    c.reports(&[Working]);
    assert_eq!(c.shown(), ["A working", "B queued"]);
}

/// Some agents read a queued message inside the turn that runs.
#[test]
fn a_message_the_running_turn_took_is_answered_with_it() {
    let mut c = Clock::new();
    c.say("A", false);
    c.reports(&[Working]);
    c.say("B", true);
    c.reports(&[TurnEnded]);
    c.after(SETTLE / 2);
    assert_eq!(c.shown(), ["B queued", "A unread"]);
    c.after(SETTLE);
    assert_eq!(c.shown(), ["A unread", "B unread"]);
}

/// After a restart, or while a plan woke the Bot, nobody knows whose turn runs.
#[test]
fn a_turn_nobody_knows_marks_no_project() {
    let mut c = Clock::new();
    c.reports(&[Working]);
    assert!(c.shown().is_empty());
    c.say("B", true);
    c.reports(&[Waiting, Working]);
    assert_eq!(c.shown(), ["B queued"], "the unknown turn goes on");
    c.reports(&[TurnEnded, Working]);
    assert_eq!(c.shown(), ["B working"]);
}

#[test]
fn a_new_message_replaces_the_unread_answer() {
    let mut c = Clock::new();
    c.say("A", false);
    c.reports(&[Working, TurnEnded]);
    c.say("A", false);
    assert_eq!(c.shown(), ["A working"]);
    c.reports(&[Working]);
    c.say("A", true);
    c.reports(&[TurnEnded]);
    assert_eq!(c.shown(), ["A queued"], "one row for each place");
}

#[test]
fn a_message_that_gets_no_answer_leaves_no_mark() {
    let mut c = Clock::new();
    let id = c.say("A", false);
    c.talks.not_sent(id);
    assert!(c.shown().is_empty(), "the host refused it");
    c.say("A", false);
    c.reports(&[Working]);
    c.talks.gone();
    assert!(c.shown().is_empty(), "the agent ended");
    c.say("A", false);
    c.after(START_LIMIT / 2);
    assert_eq!(c.shown(), ["A working"], "an agent may start slowly");
    c.after(START_LIMIT);
    assert!(c.shown().is_empty(), "the Bot never started on it");
}

#[test]
fn a_thread_is_a_place_of_its_own() {
    let mut talks = Talks::default();
    talks.said(Place::new(Some("A"), Some("th1")), false, Instant::now());
    let shown = talks.list();
    assert_eq!(
        (shown[0].project.as_deref(), shown[0].thread.as_deref()),
        (None, Some("th1"))
    );
}
