use std::os::unix::process::ExitStatusExt;
use std::process::{Child, Command};

use super::*;

fn proc(pid: u32, ppid: u32, on_terminal: bool) -> Proc {
    Proc {
        pid,
        ppid,
        on_terminal,
    }
}

#[test]
fn only_background_processes_inside_a_place_are_stopped() {
    let procs = vec![
        proc(10, 1, false),  // the daemon
        proc(11, 10, false), // the daemon's child, here in the place
        proc(20, 1, false),  // a dev server in the worktree
        proc(21, 20, false), // its worker, deeper in the worktree
        proc(30, 1, true),   // an editor on someone's terminal
        proc(40, 1, false),  // a server in the main checkout
        proc(50, 1, false),  // a server in a sibling worktree
    ];
    let cwds: HashMap<u32, PathBuf> = [
        (11, "/w/.worktrees/app-fix"),
        (20, "/w/.worktrees/app-fix"),
        (21, "/w/.worktrees/app-fix/web"),
        (30, "/w/.worktrees/app-fix"),
        (40, "/w/app"),
        (50, "/w/.worktrees/app-fix-two"),
    ]
    .into_iter()
    .map(|(pid, dir)| (pid, PathBuf::from(dir)))
    .collect();
    let dirs = [PathBuf::from("/w/.worktrees/app-fix")];
    assert_eq!(targets(&procs, &cwds, &dirs, 11), vec![20, 21]);
}

#[test]
fn ps_lines_tell_a_terminal_from_none() {
    let procs = parse_ps("  1     0 ??\n 812   1 ttys003\n 900 812 ?\nbad line\n");
    assert_eq!(
        procs,
        vec![proc(1, 0, false), proc(812, 1, true), proc(900, 812, false)]
    );
}

/// A process in its own session, with no terminal, as one an agent left.
fn detached(dir: &Path, ignore_term: bool) -> Child {
    let ignore = if ignore_term {
        "$SIG{TERM} = 'IGNORE';"
    } else {
        ""
    };
    let script = format!("use POSIX; POSIX::setsid() or die; {ignore} exec 'sleep', '30'");
    Command::new("perl")
        .args(["-e", &script])
        .current_dir(dir)
        .spawn()
        .unwrap()
}

fn root(name: &str) -> PathBuf {
    let root = std::env::temp_dir().join(format!("muxa-procs-{name}-{}", std::process::id()));
    let _ = std::fs::remove_dir_all(&root);
    std::fs::create_dir_all(root.join("place/web")).unwrap();
    std::fs::create_dir_all(root.join("elsewhere")).unwrap();
    root.canonicalize().unwrap()
}

/// Waits until the child runs `sleep` in `dir`, its signals set.
async fn started(pid: u32, dir: &Path) {
    for _ in 0..50 {
        let cwds = crate::agents::process_cwds(&[pid]).unwrap();
        let comm = Command::new("ps")
            .args(["-o", "comm=", "-p", &pid.to_string()])
            .output()
            .unwrap();
        let sleeping = String::from_utf8_lossy(&comm.stdout)
            .trim()
            .ends_with("sleep");
        if sleeping && cwds.get(&pid).is_some_and(|c| c == dir) {
            return;
        }
        tokio::time::sleep(Duration::from_millis(50)).await;
    }
    panic!("{pid} did not start in {}", dir.display());
}

#[tokio::test]
async fn a_process_still_running_in_the_place_is_stopped_and_others_stay() {
    let root = root("place");
    let mut inside = detached(&root.join("place/web"), false);
    let mut outside = detached(&root.join("elsewhere"), false);
    started(inside.id(), &root.join("place/web")).await;
    started(outside.id(), &root.join("elsewhere")).await;
    let places = [Place {
        kind: PlaceKind::Folder,
        path: root.join("place").to_string_lossy().into_owned(),
        branch: None,
    }];

    let stopped = stop_in(&places).await;

    assert_eq!(
        stopped,
        Stopped {
            ended: 1,
            killed: 0
        }
    );
    assert_eq!(inside.wait().unwrap().signal(), Some(15));
    assert!(
        outside.try_wait().unwrap().is_none(),
        "a process elsewhere runs on"
    );
    outside.kill().unwrap();
    outside.wait().unwrap();
    let _ = std::fs::remove_dir_all(&root);
}

#[tokio::test]
async fn a_read_place_is_never_searched() {
    let root = root("read");
    let mut reader = detached(&root.join("place"), false);
    started(reader.id(), &root.join("place")).await;
    let places = [Place {
        kind: PlaceKind::Read,
        path: root.join("place").to_string_lossy().into_owned(),
        branch: None,
    }];
    assert_eq!(stop_in(&places).await, Stopped::default());
    assert!(reader.try_wait().unwrap().is_none());
    reader.kill().unwrap();
    reader.wait().unwrap();
    let _ = std::fs::remove_dir_all(&root);
}

#[tokio::test]
async fn a_process_that_ignores_term_gets_kill_after_the_wait() {
    let root = root("kill");
    let mut stubborn = detached(&root.join("place"), true);
    started(stubborn.id(), &root.join("place")).await;
    let stopped = stop(&[stubborn.id()], Duration::from_millis(400)).await;
    assert_eq!(
        stopped,
        Stopped {
            ended: 0,
            killed: 1
        }
    );
    assert_eq!(stubborn.wait().unwrap().signal(), Some(9));
    let _ = std::fs::remove_dir_all(&root);
}
