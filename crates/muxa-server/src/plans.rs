//! The plan of a Thread (ADR 0125): how its steps change with what the Bot,
//! the Tasks and the user do. State only: `plan_runner` starts the steps and
//! wakes the Bot. The text never reaches a log.

use std::collections::BTreeSet;

use muxa_inbox::NewItem;
use muxa_protocol::v2::{
    ItemKind, PlaceSpec, Plan, PlanState, PlanStep, StepReport, StepState, Thread, ThreadRecord,
};

use crate::threads::{Threads, find_task, kept, next_id, push};

pub const MAX_STEPS: usize = 8;
/// Changes the Bot may ask of one step before the user reviews it.
pub const MAX_CHANGES: u32 = 2;
/// Failures of one step after which the plan asks the user.
const MAX_FAILURES: u32 = 2;
/// Wakes for one Thread without a word from the user.
pub const MAX_WAKES: u32 = 20;
/// The host tells an idle Bot again when it did nothing about it, in seconds.
const TELL_AGAIN: u64 = 300;
const MAX_ID: usize = 32;

/// A step as the Bot writes it.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct NewStep {
    pub id: String,
    pub title: String,
    pub goal: String,
    pub place: PlaceSpec,
    pub after: Vec<String>,
    /// Paths in the Bot's place (ADR 0134).
    pub images: Vec<String>,
    /// ADR 0135; none: the Thread's.
    pub agent: Option<String>,
}

/// The Thread a plan makes when it names none.
pub(crate) struct NewThread<'a> {
    pub workspace: &'a str,
    pub project: Option<&'a str>,
    pub agent: Option<&'a str>,
    pub title: &'a str,
}

/// What the Bot did with a step.
pub(crate) enum Verdict {
    Accept,
    Change,
}

fn is_open(state: PlanState) -> bool {
    matches!(
        state,
        PlanState::Proposed | PlanState::Active | PlanState::Asking
    )
}

fn step_mut<'a>(t: &'a mut Thread, terminal: &str) -> Option<&'a mut PlanStep> {
    let steps = &mut t.plan.as_mut()?.steps;
    steps
        .iter_mut()
        .find(|s| s.terminal.as_deref() == Some(terminal))
}

pub(crate) fn step_started(t: &mut Thread, step: &str, terminal: &str) {
    let Some(plan) = &mut t.plan else { return };
    if let Some(s) = plan.steps.iter_mut().find(|s| s.id == step) {
        s.terminal = Some(terminal.to_owned());
        s.state = StepState::Working;
        s.report = None;
    }
}

pub(crate) fn step_moved(t: &mut Thread, old: &str, new: &str) {
    if let Some(s) = step_mut(t, old) {
        s.terminal = Some(new.to_owned());
    }
}

/// The user closed the Task. The steps that need it cannot go on.
pub(crate) fn step_closed(t: &mut Thread, terminal: &str) {
    if let Some(s) = step_mut(t, terminal) {
        let why = format!("You closed the Task of {:?}.", s.title);
        stop(t, Some(why));
    }
}

pub(crate) fn stop(t: &mut Thread, why: Option<String>) {
    if let Some(plan) = t.plan.as_mut().filter(|p| is_open(p.state)) {
        plan.state = PlanState::Stopped;
        plan.why = why;
    }
}

fn ask(plan: &mut Plan, why: String) {
    plan.state = PlanState::Asking;
    plan.why = Some(why);
    plan.revision += 1;
}

/// The plan goes on because the user spoke.
fn go_on(plan: &mut Plan) {
    plan.state = PlanState::Active;
    plan.why = None;
    plan.wakes = 0;
    for s in &mut plan.steps {
        s.failures = 0;
    }
}

fn finish(plan: &mut Plan) {
    if plan.state == PlanState::Active && plan.steps.iter().all(|s| s.state == StepState::Accepted)
    {
        plan.state = PlanState::Done;
        plan.report = None;
        plan.told = None;
        plan.revision += 1;
    }
}

/// Whether the Bot has to hear about the step at `now`.
fn has_news(s: &PlanStep, now: u64) -> bool {
    let again = |told: u64| now.saturating_sub(told) >= TELL_AGAIN;
    match s.state {
        StepState::Review | StepState::Failed => s.told.is_none_or(again),
        _ => s.reply.is_some() && s.told.is_none(),
    }
}

/// Whether the host has to wake the Bot for the Thread at `now`.
pub(crate) fn needs_bot(t: &Thread, now: u64) -> bool {
    t.plan.as_ref().is_some_and(|p| match p.state {
        PlanState::Active => p.steps.iter().any(|s| has_news(s, now)),
        // Told once: without the Bot's report the user has the steps' notes.
        PlanState::Done => p.report.is_none() && p.told.is_none(),
        _ => false,
    })
}

/// The next step the host can start.
pub(crate) fn ready(plan: &Plan) -> Option<&PlanStep> {
    let accepted = |id: &String| {
        let s = plan.steps.iter().find(|s| s.id == *id);
        s.is_some_and(|s| s.state == StepState::Accepted)
    };
    plan.steps.iter().find(|s| {
        plan.state == PlanState::Active
            && s.state == StepState::Waiting
            && s.after.iter().all(accepted)
    })
}

/// Pure. The steps of a new plan: the started ones of `old` as they are,
/// then `new`. The reasons go to the Bot.
pub(crate) fn merged(old: Option<&Plan>, new: Vec<NewStep>) -> Result<Vec<PlanStep>, String> {
    let mut steps: Vec<PlanStep> = old
        .into_iter()
        .flat_map(|p| &p.steps)
        .filter(|s| s.terminal.is_some())
        .cloned()
        .collect();
    if new.is_empty() {
        return Err("a plan has at least one new step".into());
    }
    for n in new {
        let id_ok = !n.id.is_empty()
            && n.id.len() <= MAX_ID
            && n.id
                .bytes()
                .all(|b| b.is_ascii_lowercase() || b.is_ascii_digit() || b == b'-');
        if !id_ok {
            return Err(format!(
                "step id {:?}: use 1 to {MAX_ID} of a-z, 0-9 and -",
                n.id
            ));
        }
        if let Some(s) = steps.iter().find(|s| s.id == n.id) {
            let why = if s.terminal.is_some() {
                "started already and stays in the plan; leave it out"
            } else {
                "is there twice"
            };
            return Err(format!("step {} {why}", n.id));
        }
        steps.push(PlanStep {
            id: n.id,
            title: n.title,
            goal: n.goal,
            place: n.place,
            after: n.after,
            images: n.images,
            agent: n.agent,
            state: StepState::Waiting,
            terminal: None,
            changes: 0,
            failures: 0,
            report: None,
            accepted: None,
            reply: None,
            told: None,
        });
    }
    if steps.len() > MAX_STEPS {
        return Err(format!("a plan has at most {MAX_STEPS} steps"));
    }
    check_order(&steps)?;
    check_branches(&steps)?;
    set_bases(&mut steps)?;
    Ok(steps)
}

fn check_order(steps: &[PlanStep]) -> Result<(), String> {
    let mut done: BTreeSet<&str> = BTreeSet::new();
    for s in steps {
        if let Some(a) = s.after.iter().find(|a| !steps.iter().any(|s| s.id == **a)) {
            return Err(format!("step {}: no step {a:?} to wait for", s.id));
        }
    }
    while done.len() < steps.len() {
        let free = |s: &&PlanStep| {
            !done.contains(s.id.as_str()) && s.after.iter().all(|a| done.contains(a.as_str()))
        };
        let Some(next) = steps.iter().find(free) else {
            return Err("some steps wait for each other".into());
        };
        done.insert(&next.id);
    }
    Ok(())
}

fn branch_of(s: &PlanStep) -> Option<(&str, &str)> {
    match &s.place {
        PlaceSpec::Branch { repo, branch, .. } => Some((repo, branch)),
        _ => None,
    }
}

fn check_branches(steps: &[PlanStep]) -> Result<(), String> {
    let mut seen = BTreeSet::new();
    for s in steps {
        if let Some((repo, branch)) = branch_of(s)
            && !seen.insert((repo, branch))
        {
            return Err(format!(
                "step {}: another step has the branch {branch} of {repo}",
                s.id
            ));
        }
    }
    Ok(())
}

/// A step that waits for another one of its repo starts from that one's
/// branch: nothing is merged before the user approves.
fn set_bases(steps: &mut [PlanStep]) -> Result<(), String> {
    for i in 0..steps.len() {
        let Some((repo, _)) = branch_of(&steps[i]) else {
            continue;
        };
        let earlier: Vec<String> = steps
            .iter()
            .filter(|s| steps[i].after.contains(&s.id))
            .filter_map(branch_of)
            .filter(|(r, _)| *r == repo)
            .map(|(_, b)| b.to_owned())
            .collect();
        let id = steps[i].id.clone();
        if let PlaceSpec::Branch { base, .. } = &mut steps[i].place
            && base.is_none()
        {
            if earlier.len() > 1 {
                return Err(format!(
                    "step {id} waits for several branches of one repo; \
                     name the one to start from as base, or put those steps in order"
                ));
            }
            *base = earlier.into_iter().next();
        }
    }
    Ok(())
}

impl Threads {
    /// The Bot's plan for `thread`, or for a new Thread. The Thread's id.
    pub(crate) fn propose(
        &self,
        thread: Option<&str>,
        new: &NewThread<'_>,
        summary: Option<String>,
        steps: Vec<NewStep>,
    ) -> Result<String, String> {
        // Checked before anything changes, on the Thread as it is now.
        let old = thread.and_then(|id| self.get(id));
        merged(
            old.as_ref().and_then(|r| r.thread.plan.as_ref()),
            steps.clone(),
        )?;
        let mut made = Err("the Thread is gone".to_owned());
        self.change(|list, now| {
            let at = match thread {
                Some(id) => list.iter().position(|r| r.thread.id == id),
                None => {
                    list.push(ThreadRecord {
                        outputs: Vec::new(),
                        thread: Thread {
                            id: next_id(list),
                            workspace: Some(new.workspace.to_owned()),
                            project: new.project.map(str::to_owned),
                            agent: new.agent.map(str::to_owned),
                            title: new.title.to_owned(),
                            created: now,
                            done: false,
                            tasks: Vec::new(),
                            plan: None,
                        },
                        log: Vec::new(),
                    });
                    Some(list.len() - 1)
                }
            };
            let Some(r) = at.map(|at| &mut list[at]) else {
                return false;
            };
            let old = r.thread.plan.take();
            let steps = match merged(old.as_ref(), steps) {
                Ok(steps) => steps,
                Err(why) => {
                    made = Err(why);
                    return false;
                }
            };
            r.thread.done = false;
            r.thread.plan = Some(Plan {
                state: PlanState::Proposed,
                revision: old.as_ref().map_or(1, |p| p.revision + 1),
                summary,
                steps,
                why: None,
                report: None,
                wakes: old.map_or(0, |p| p.wakes),
                told: None,
            });
            let text = outline(&r.thread);
            push(r, now, "plan", text.as_deref(), None);
            made = Ok(r.thread.id.clone());
            true
        })?;
        made
    }

    /// `plan-approve`: the plan the user saw starts, or goes on.
    pub(crate) fn approve_plan(&self, id: &str, revision: u32) -> Result<(), Denied> {
        let mut done = Err(Denied::NotFound);
        self.change_plan(id, |r, now| {
            let Some(plan) = &mut r.thread.plan else {
                return false;
            };
            let waits = matches!(plan.state, PlanState::Proposed | PlanState::Asking);
            if !waits || plan.revision != revision {
                done = Err(Denied::Changed);
                return false;
            }
            go_on(plan);
            for s in &mut plan.steps {
                s.told = None;
            }
            r.thread.done = false;
            push(r, now, "plan-approved", None, None);
            done = Ok(());
            true
        })
        .map_err(Denied::Failed)?;
        done
    }

    /// `plan-stop`. A Thread without a Task is done with it.
    pub(crate) fn stop_plan(&self, id: &str) -> Result<(), Denied> {
        let mut done = Err(Denied::NotFound);
        self.change_plan(id, |r, now| {
            let Some(plan) = &r.thread.plan else {
                return false;
            };
            done = Ok(());
            if !is_open(plan.state) {
                return false;
            }
            stop(&mut r.thread, None);
            r.thread.done = r.thread.tasks.iter().all(|t| t.closed);
            push(r, now, "plan-stopped", None, None);
            true
        })
        .map_err(Denied::Failed)?;
        done
    }

    /// `thread-done` ends an open plan: its waiting steps never start.
    pub(crate) fn end_plan(&self, id: &str) -> Result<(), String> {
        self.change_plan(id, |r, _| {
            let open = r.thread.plan.as_ref().is_some_and(|p| is_open(p.state));
            stop(&mut r.thread, Some("You marked the Thread done.".into()));
            open
        })
    }

    /// Whether the plan still runs and the step did not start yet.
    pub(crate) fn step_waits(&self, id: &str, step: &str) -> bool {
        let plan = self.get(id).and_then(|r| r.thread.plan);
        plan.is_some_and(|p| {
            let waits = |s: &PlanStep| s.id == step && s.state == StepState::Waiting;
            p.state == PlanState::Active && p.steps.iter().any(waits)
        })
    }

    /// The user wrote to the Bot about this Thread: an asking plan goes on.
    pub(crate) fn user_spoke(&self, id: &str) -> Result<(), String> {
        self.change_plan(id, |r, now| {
            let Some(plan) = &mut r.thread.plan else {
                return false;
            };
            plan.wakes = 0;
            if plan.state == PlanState::Asking {
                go_on(plan);
                // The Bot reads the steps with this message.
                for s in &mut plan.steps {
                    s.told = Some(now);
                }
            }
            true
        })
    }

    /// The Bot's verdict on a step. `asked`: the user wrote since its last
    /// actions. The step as it is now.
    pub(crate) fn judge(
        &self,
        id: &str,
        step: &str,
        verdict: &Verdict,
        text: &str,
        asked: bool,
    ) -> Result<PlanStep, String> {
        let mut done = Err(format!("no Thread {id} with a plan"));
        self.change_plan(id, |r, now| {
            let Some(plan) = &mut r.thread.plan else {
                return false;
            };
            // The user answered in the talk, not on the question itself.
            if asked && plan.state == PlanState::Asking {
                go_on(plan);
            }
            if plan.state != PlanState::Active {
                done = Err("the plan does not run; wait for the user".into());
                return false;
            }
            let Some(s) = plan.steps.iter_mut().find(|s| s.id == step) else {
                done = Err(format!("no step {step:?} in this plan"));
                return false;
            };
            let yours = matches!(s.state, StepState::Review | StepState::Failed);
            let accept = matches!(verdict, Verdict::Accept);
            let open = yours || (asked && s.state == StepState::User);
            if !open || (accept && s.state == StepState::Failed) {
                done = Err(format!("step {step} does not wait for that from you"));
                return false;
            }
            let terminal = s.terminal.clone();
            if accept {
                s.state = StepState::Accepted;
                s.accepted = Some(text.to_owned());
                s.told = None;
                done = Ok(s.clone());
                finish(plan);
                push(r, now, "accepted", Some(text), terminal.as_deref());
                return true;
            }
            if !asked && terminal.is_some() {
                if s.changes >= MAX_CHANGES {
                    s.state = StepState::User;
                    done = Ok(s.clone());
                    return true;
                }
                s.changes += 1;
            }
            // A step that never started is tried again.
            if terminal.is_none() {
                s.state = StepState::Waiting;
                s.report = None;
            }
            s.told = Some(now);
            done = Ok(s.clone());
            true
        })?;
        done
    }

    /// The Bot asks the user; the plan starts nothing until the answer.
    pub(crate) fn ask_user(&self, id: &str, why: &str) -> Result<(), String> {
        let mut done = Err(format!("no Thread {id} with a running plan"));
        self.change_plan(id, |r, now| {
            let running = |p: &&mut Plan| p.state == PlanState::Active;
            let Some(plan) = r.thread.plan.as_mut().filter(running) else {
                return false;
            };
            ask(plan, why.to_owned());
            push(r, now, "asked", Some(why), None);
            done = Ok(());
            true
        })?;
        done
    }

    /// What the Bot says about the finished plan, for the user's review.
    pub(crate) fn report_plan(&self, id: &str, text: &str) -> Result<(), String> {
        let mut done = Err(format!("no Thread {id} whose steps are all accepted"));
        self.change_plan(id, |r, _| {
            let finished = |p: &&mut Plan| p.state == PlanState::Done;
            let Some(plan) = r.thread.plan.as_mut().filter(finished) else {
                return false;
            };
            plan.report = Some(text.to_owned());
            done = Ok(());
            true
        })?;
        done
    }

    /// The user approved one step's review: its Task stays until the end.
    /// False when no running plan has it.
    pub(crate) fn user_accepts(&self, terminal: &str) -> Result<bool, String> {
        let mut took = false;
        self.change(|list, now| {
            let Some((r, _)) = find_task(list, terminal) else {
                return false;
            };
            let r = &mut list[r];
            if r.thread.plan.as_ref().is_none_or(|p| !is_open(p.state)) {
                return false;
            }
            let Some(s) = step_mut(&mut r.thread, terminal) else {
                return false;
            };
            s.state = StepState::Accepted;
            s.told = None;
            took = true;
            if let Some(plan) = &mut r.thread.plan {
                plan.wakes = 0;
                finish(plan);
            }
            push(r, now, "accepted", None, Some(terminal));
            true
        })?;
        Ok(took)
    }

    /// The step's Task works again after a reply: from the user, or from the
    /// Bot.
    pub(crate) fn step_goes_on(
        &self,
        terminal: &str,
        by_user: bool,
        text: &str,
    ) -> Result<(), String> {
        self.change(|list, _| {
            let Some((r, _)) = find_task(list, terminal) else {
                return false;
            };
            let thread = &mut list[r].thread;
            if thread
                .plan
                .as_ref()
                .is_none_or(|p| p.state == PlanState::Stopped)
            {
                return false;
            }
            let Some(s) = step_mut(thread, terminal) else {
                return false;
            };
            s.state = StepState::Working;
            s.report = None;
            if by_user {
                (s.changes, s.failures) = (0, 0);
                s.reply = Some(crate::threads::cut(text));
                s.told = None;
            }
            if let Some(plan) = &mut thread.plan {
                if by_user {
                    plan.wakes = 0;
                }
                if plan.state == PlanState::Done {
                    plan.state = PlanState::Active;
                }
            }
            true
        })
    }

    /// Whether a plan takes the item a Task made: the Bot looks at it first.
    /// A plan that cannot be saved leaves it to the Inbox.
    pub fn took(&self, new: &NewItem) -> bool {
        let Some(terminal) = new.terminal.as_deref() else {
            return false;
        };
        let report = StepReport {
            note: new.note.clone().unwrap_or_default(),
            links: new.extra.links.clone(),
            files: new.extra.files.clone(),
        };
        let (saved, took) = match new.kind {
            ItemKind::Review => self.step_asks(terminal, report),
            ItemKind::Failed => self.step_failed(terminal, None, report.note),
            _ => return false,
        };
        let ok = saved.is_ok();
        kept(terminal, saved);
        if ok && took && new.kind == ItemKind::Review {
            // The Inbox, which `threads::watch` follows, does not get this one.
            let (files, links) = (&new.extra.files, &new.extra.links);
            kept(terminal, self.reviewed(terminal, files, links));
        }
        ok && took
    }

    pub(crate) fn step_asks(
        &self,
        terminal: &str,
        report: StepReport,
    ) -> (Result<(), String>, bool) {
        let mut took = false;
        let saved = self.change(|list, now| {
            let Some((r, s)) = open_step(list, terminal) else {
                return false;
            };
            if !matches!(
                s.state,
                StepState::Working | StepState::Review | StepState::Failed
            ) {
                return false;
            }
            took = true;
            if s.state == StepState::Review && s.report.as_ref() == Some(&report) {
                return false;
            }
            s.state = StepState::Review;
            s.told = None;
            let note = report.note.clone();
            s.report = Some(report);
            push(&mut list[r], now, "review", Some(&note), Some(terminal));
            true
        });
        (saved, took)
    }

    /// The step's agent failed, or the step did not start (`step` names it
    /// in its Thread then).
    pub(crate) fn step_failed(
        &self,
        terminal: &str,
        step: Option<(&str, &str)>,
        why: String,
    ) -> (Result<(), String>, bool) {
        let mut took = false;
        let saved = self.change(|list, now| {
            let at = match step {
                Some((thread, step)) => {
                    list.iter()
                        .position(|r| r.thread.id == thread)
                        .and_then(|r| {
                            let plan = list[r].thread.plan.as_ref()?;
                            Some((r, plan.steps.iter().position(|s| s.id == step)?))
                        })
                }
                None => open_step(list, terminal).map(|(r, _)| r).and_then(|r| {
                    let steps = &list[r].thread.plan.as_ref()?.steps;
                    let own = |s: &PlanStep| s.terminal.as_deref() == Some(terminal);
                    Some((r, steps.iter().position(own)?))
                }),
            };
            let Some((r, at)) = at else { return false };
            let Some(plan) = &mut list[r].thread.plan else {
                return false;
            };
            let s = &mut plan.steps[at];
            took = matches!(
                s.state,
                StepState::Waiting | StepState::Working | StepState::Failed | StepState::Review
            );
            // The same dead agent is reported again after a restart.
            if !matches!(s.state, StepState::Waiting | StepState::Working) {
                return false;
            }
            s.state = StepState::Failed;
            s.failures += 1;
            s.told = None;
            let asks = (s.failures >= MAX_FAILURES)
                .then(|| format!("The step {:?} failed twice. {why}", s.title));
            s.report = Some(StepReport {
                note: why.clone(),
                ..StepReport::default()
            });
            let terminal = s.terminal.clone();
            if let Some(asks) = asks.filter(|_| plan.state == PlanState::Active) {
                ask(plan, asks);
            }
            push(&mut list[r], now, "failed", Some(&why), terminal.as_deref());
            true
        });
        (saved, took)
    }

    /// The Bot heard about the news of the Threads `ids`.
    pub(crate) fn told(&self, ids: &[String]) -> Result<(), String> {
        self.change(|list, now| {
            for r in list.iter_mut().filter(|r| ids.contains(&r.thread.id)) {
                let Some(plan) = &mut r.thread.plan else {
                    continue;
                };
                plan.wakes += 1;
                if plan.state == PlanState::Done {
                    plan.told = Some(now);
                }
                for s in plan.steps.iter_mut().filter(|s| has_news(s, now)) {
                    s.told = Some(now);
                    s.reply = None;
                }
            }
            true
        })
    }

    /// The user has the step's report now.
    pub(crate) fn step_with_user(&self, terminal: &str) -> Result<(), String> {
        self.change(|list, _| {
            let Some((r, _)) = find_task(list, terminal) else {
                return false;
            };
            let Some(s) = step_mut(&mut list[r].thread, terminal) else {
                return false;
            };
            std::mem::replace(&mut s.state, StepState::User) != StepState::User
        })
    }

    fn change_plan(
        &self,
        id: &str,
        f: impl FnOnce(&mut ThreadRecord, u64) -> bool,
    ) -> Result<(), String> {
        self.change(|list, now| {
            let found = list.iter_mut().find(|r| r.thread.id == id);
            found.is_some_and(|r| f(r, now))
        })
    }
}

/// Why the user's answer to a plan was not taken.
#[derive(Debug, PartialEq, Eq)]
pub(crate) enum Denied {
    NotFound,
    /// It is not the plan the user saw, or it does not wait for them.
    Changed,
    Failed(String),
}

fn open_step<'a>(
    list: &'a mut [ThreadRecord],
    terminal: &str,
) -> Option<(usize, &'a mut PlanStep)> {
    let (r, _) = find_task(list, terminal)?;
    let thread = &mut list[r].thread;
    thread.plan.as_ref().filter(|p| is_open(p.state))?;
    Some((r, step_mut(thread, terminal)?))
}

/// Pure. The plan's steps as Markdown, for the Inbox and the log.
pub(crate) fn outline(thread: &Thread) -> Option<String> {
    let plan = thread.plan.as_ref()?;
    let mut text = plan.summary.clone().unwrap_or_default();
    if !text.is_empty() {
        text.push_str("\n\n");
    }
    for (i, s) in plan.steps.iter().enumerate() {
        let place = match &s.place {
            PlaceSpec::Branch { repo, branch, .. } => format!("{repo}, branch {branch}"),
            PlaceSpec::Read { repo } => format!("reads {repo}"),
            _ => "reads every repo".to_owned(),
        };
        let after: Vec<&str> = plan
            .steps
            .iter()
            .filter(|o| s.after.contains(&o.id))
            .map(|o| o.title.as_str())
            .collect();
        let after = match after.as_slice() {
            [] => String::new(),
            all => format!("; after {}", all.join(", ")),
        };
        // The user approves the agent with the step.
        let on = match s
            .agent
            .as_ref()
            .or(thread.agent.as_ref())
            .map(String::as_str)
        {
            Some("codex") => ", on Codex",
            Some(_) => ", on Claude Code",
            None => "",
        };
        text.push_str(&format!(
            "{}. **{}** ({place}{on}{after})\n",
            i + 1,
            s.title
        ));
    }
    Some(text)
}

#[cfg(test)]
#[path = "plans_tests.rs"]
mod tests;
