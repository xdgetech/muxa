use std::fs;
use std::path::PathBuf;

use super::*;

fn temp(name: &str) -> PathBuf {
    let path = std::env::temp_dir().join(format!("muxa-images-{}-{name}", std::process::id()));
    let _ = fs::remove_dir_all(&path);
    fs::create_dir_all(&path).unwrap();
    path.canonicalize().unwrap()
}

#[test]
fn a_kept_image_has_one_name_in_every_place() {
    let (state, bot, task) = (temp("state"), temp("bot"), temp("task"));
    let one = keep(&state, "login.png", b"1", &[]).unwrap();
    let two = keep(&state, "login.png", b"2", &[]).unwrap();
    assert!(one != two && one.starts_with("login-") && one.ends_with(".png"));
    let both = [one.clone(), two.clone()];
    place(&state, &bot, &both).unwrap();
    // Another try of the same message.
    place(&state, &bot, &both).unwrap();
    copy(&bot, &task, &both).unwrap();
    let there = |n: &str| fs::read(task.join(".muxa/uploads").join(n)).unwrap();
    assert_eq!((there(&one), there(&two)), (b"1".to_vec(), b"2".to_vec()));
    assert_eq!(fs::read_dir(task.join(".muxa/uploads")).unwrap().count(), 2);

    forget(&state, &both);
    let why = place(&state, &task, &both).unwrap_err().to_string();
    assert!(why.contains("no longer on the host"), "{why}");
}

#[test]
fn the_bot_cannot_name_a_file_outside_its_folder() {
    let (bot, task, other) = (temp("bot-link"), temp("task-link"), temp("other"));
    fs::write(other.join("secret"), "s").unwrap();
    let uploads = bot.join(".muxa/uploads");
    fs::create_dir_all(&uploads).unwrap();
    std::os::unix::fs::symlink(other.join("secret"), uploads.join("a.png")).unwrap();
    let names = ["a.png".to_owned()];
    assert!(check(&bot, &names).is_err(), "a link to another file");
    assert!(copy(&bot, &task, &names).is_err());

    fs::remove_dir_all(&uploads).unwrap();
    fs::write(other.join("a.png"), "s").unwrap();
    std::os::unix::fs::symlink(&other, &uploads).unwrap();
    assert!(check(&bot, &names).is_err(), "a link to another folder");
}

#[test]
fn a_task_keeps_its_own_file_of_the_same_name() {
    let (bot, task) = (temp("bot-same"), temp("task-same"));
    for (place, text) in [(&bot, "new"), (&task, "old")] {
        fs::create_dir_all(place.join(".muxa/uploads")).unwrap();
        fs::write(place.join(".muxa/uploads/a.png"), text).unwrap();
    }
    let why = copy(&bot, &task, &["a.png".to_owned()])
        .unwrap_err()
        .to_string();
    assert!(why.contains("use a new name"), "{why}");
    assert_eq!(
        fs::read_to_string(task.join(".muxa/uploads/a.png")).unwrap(),
        "old"
    );
}

#[test]
fn an_old_image_goes_unless_a_message_waits_with_it() {
    let state = temp("old");
    let (gone, waits) = (
        keep(&state, "a.png", b"1", &[]).unwrap(),
        keep(&state, "b.png", b"2", &[]).unwrap(),
    );
    let old = SystemTime::now() - MAX_AGE - Duration::from_secs(60);
    for name in [&gone, &waits] {
        let file = fs::File::options()
            .write(true)
            .open(state.join(KEPT).join(name))
            .unwrap();
        file.set_modified(old).unwrap();
    }
    keep(&state, "c.png", b"3", std::slice::from_ref(&waits)).unwrap();
    assert!(!state.join(KEPT).join(&gone).exists());
    assert!(state.join(KEPT).join(&waits).exists());
}

#[test]
fn a_long_name_still_fits() {
    let name = unique(&format!("{}.png", "あ".repeat(90)), 7);
    assert!(
        name.len() <= MAX_NAME && name.ends_with("-00000007.png"),
        "{name}"
    );
}
