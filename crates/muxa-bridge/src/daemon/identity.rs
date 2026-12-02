//! The host's identity in `welcome` (ADR 0109): an id made once and kept in
//! the daemon dir, and the computer's name.

use std::io::{Read, Write};
use std::path::Path;
use std::process::Command;

use muxa_protocol::v2::HostInfo;

/// The file in the daemon dir that keeps the id.
pub const FILE: &str = "host-id";

/// The kept id, or a new one written first. The name is read every start,
/// so a renamed computer shows its new name.
pub fn load(dir: &Path) -> std::io::Result<HostInfo> {
    Ok(HostInfo {
        id: id(dir)?,
        name: computer_name(),
    })
}

fn id(dir: &Path) -> std::io::Result<String> {
    let path = dir.join(FILE);
    match std::fs::read_to_string(&path) {
        Ok(text) if valid(text.trim()) => return Ok(text.trim().to_owned()),
        Ok(_) => tracing::warn!(path = %path.display(), "host id not valid; making a new one"),
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => {}
        Err(e) => return Err(e),
    }
    let id = random_id()?;
    let tmp = dir.join(format!("{FILE}.tmp"));
    let mut file = std::fs::File::create(&tmp)?;
    file.write_all(format!("{id}\n").as_bytes())?;
    file.sync_all()?;
    std::fs::rename(&tmp, &path)?;
    Ok(id)
}

fn valid(id: &str) -> bool {
    id.len() == 32 && id.bytes().all(|b| b.is_ascii_hexdigit())
}

fn random_id() -> std::io::Result<String> {
    let mut bytes = [0u8; 16];
    std::fs::File::open("/dev/urandom")?.read_exact(&mut bytes)?;
    Ok(bytes.iter().map(|b| format!("{b:02x}")).collect())
}

/// macOS's Computer Name (what Sharing shows), else `hostname`, else `host`.
fn computer_name() -> String {
    let tries: &[(&str, &[&str])] = &[("scutil", &["--get", "ComputerName"]), ("hostname", &[])];
    tries
        .iter()
        .filter(|(program, _)| *program != "scutil" || cfg!(target_os = "macos"))
        .find_map(|(program, args)| {
            let out = Command::new(program).args(*args).output().ok()?;
            let name = String::from_utf8(out.stdout).ok()?.trim().to_owned();
            (out.status.success() && !name.is_empty()).then_some(name)
        })
        .unwrap_or_else(|| "host".to_owned())
}

#[cfg(test)]
mod tests {
    use super::*;

    fn dir(name: &str) -> std::path::PathBuf {
        let dir = std::env::temp_dir().join(format!("muxa-identity-{}-{name}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        dir
    }

    #[test]
    fn the_id_is_made_once_and_kept() {
        let dir = dir("kept");
        let first = load(&dir).unwrap();
        let again = load(&dir).unwrap();
        assert!(valid(&first.id));
        assert_eq!(first.id, again.id);
        assert!(!first.name.is_empty());
    }

    #[test]
    fn a_broken_id_file_gets_a_new_id() {
        let dir = dir("broken");
        std::fs::write(dir.join(FILE), "not an id\n").unwrap();
        let info = load(&dir).unwrap();
        assert!(valid(&info.id));
        assert_eq!(
            std::fs::read_to_string(dir.join(FILE)).unwrap().trim(),
            info.id
        );
    }
}
