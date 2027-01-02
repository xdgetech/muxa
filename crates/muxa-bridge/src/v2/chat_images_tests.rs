use std::os::unix::fs::symlink;

use super::*;
use crate::v2::adopt::tests::temp;

const PNG: &[u8] = b"\x89PNG\r\n\x1a\nmade up";

fn write(file: &Path, bytes: &[u8]) {
    std::fs::create_dir_all(file.parent().unwrap()).unwrap();
    std::fs::write(file, bytes).unwrap();
}

/// A Task's folder, the images of its conversation, and those of another.
struct Host {
    base: PathBuf,
    task: PathBuf,
    made: PathBuf,
}

impl Host {
    fn new(name: &str) -> Host {
        let base = temp(name);
        let task = base.join("tasks/fix-1");
        let made = base.join("codex/generated_images/c1");
        std::fs::create_dir_all(&task).unwrap();
        std::fs::create_dir_all(&made).unwrap();
        Host { base, task, made }
    }

    fn read(&self, named: &str) -> Result<Vec<u8>, String> {
        let content = load(&self.task, Some(&self.made), named).map_err(|e| e.to_string())?;
        assert_eq!(content.path, named, "the client finds its request again");
        Ok(STANDARD.decode(content.data.unwrap()).unwrap())
    }

    fn at(&self, path: &str) -> String {
        self.base.join(path).display().to_string()
    }
}

impl Drop for Host {
    fn drop(&mut self) {
        let _ = std::fs::remove_dir_all(&self.base);
    }
}

#[test]
fn an_image_in_the_folder_opens_however_the_agent_names_it() {
    let h = Host::new("chat-images-in");
    write(&h.task.join("Output/比較 1.png"), PNG);
    write(&h.task.join("100%25.png"), PNG);
    let absolute = h.at("tasks/fix-1/Output/比較 1.png");
    for named in [
        "Output/比較 1.png",
        "./Output/比較 1.png",
        "./Output/%E6%AF%94%E8%BC%83%201.png",
        absolute.as_str(),
        &format!("file://{}", absolute.replace(' ', "%20")),
        "100%25.png",
    ] {
        assert_eq!(h.read(named).as_deref(), Ok(PNG), "{named}");
    }
}

#[test]
fn only_this_conversations_generated_images_open_outside_the_folder() {
    let h = Host::new("chat-images-made");
    write(&h.made.join("exec-1.png"), PNG);
    write(&h.base.join("codex/generated_images/c2/exec-2.png"), PNG);
    let own = h.at("codex/generated_images/c1/exec-1.png");
    assert_eq!(h.read(&own).as_deref(), Ok(PNG));
    for other in [
        h.at("codex/generated_images/c2/exec-2.png"),
        h.at("codex/generated_images/c1/../c2/exec-2.png"),
        h.at("codex/generated_images/c1/%2E%2E/c2/exec-2.png"),
    ] {
        assert_eq!(h.read(&other).unwrap_err(), OUTSIDE, "{other}");
    }
    // Claude Code generates none.
    let none = load(&h.task, None, &own).unwrap_err().to_string();
    assert_eq!(none, OUTSIDE);
}

#[test]
fn nothing_outside_the_folder_opens() {
    let h = Host::new("chat-images-out");
    write(&h.base.join("secret.png"), PNG);
    write(&h.base.join("tasks/fix-10/other.png"), PNG);
    symlink(h.base.join("secret.png"), h.task.join("link.png")).unwrap();
    symlink(&h.base, h.task.join("up")).unwrap();
    for named in [
        "../../secret.png".to_owned(),
        "a/../../../secret.png".to_owned(),
        "%2E%2E/%2E%2E/secret.png".to_owned(),
        "link.png".to_owned(),
        "up/secret.png".to_owned(),
        h.at("secret.png"),
        format!("file://{}", h.at("secret.png")),
        h.at("tasks/fix-1/../../secret.png"),
        h.at("tasks/fix-10/other.png"),
    ] {
        assert_eq!(h.read(&named).unwrap_err(), OUTSIDE, "{named}");
    }
    assert!(h.read("https://example.com/a.png").is_err());
}

#[test]
fn only_an_image_opens_whatever_its_name_says() {
    let h = Host::new("chat-images-kind");
    write(&h.task.join(".env"), b"KEY=made-up");
    write(&h.task.join("env.png"), b"KEY=made-up");
    write(&h.task.join("empty.png"), b"");
    write(&h.task.join("image.txt"), PNG);
    std::fs::create_dir(h.task.join("folder.png")).unwrap();
    symlink(h.task.join(".env"), h.task.join("link.png")).unwrap();
    for named in [
        ".env",
        "env.png",
        "empty.png",
        "image.txt",
        "link.png",
        "folder.png",
    ] {
        assert_eq!(h.read(named).unwrap_err(), NOT_IMAGE, "{named}");
    }
    for named in ["gone.png", "env.png/a.png"] {
        assert_eq!(h.read(named).unwrap_err(), GONE, "{named}");
    }
}

#[test]
fn a_large_image_says_why_it_is_not_sent() {
    let h = Host::new("chat-images-large");
    let file = h.task.join("large.png");
    write(&file, PNG);
    let grow = std::fs::OpenOptions::new().write(true).open(&file).unwrap();
    grow.set_len(MAX_SENT + 1).unwrap();
    let why = h.read("large.png").unwrap_err();
    assert!(why.contains("larger than 11 MB"), "{why}");
}

#[test]
fn every_format_of_the_apps_is_known_by_its_header() {
    let headers: [&[u8]; 5] = [
        PNG,
        b"\xff\xd8\xff\xe0",
        b"GIF89a",
        b"RIFF\0\0\0\0WEBPVP8 ",
        b"\0\0\0\x18ftypheic",
    ];
    for header in headers {
        assert!(has_image_header(header), "{header:?}");
    }
    assert!(!has_image_header(b"<svg onload=\"x\">"));
    assert!(!has_image_header(b"RIFF\0\0\0\0WAVE"));
}
