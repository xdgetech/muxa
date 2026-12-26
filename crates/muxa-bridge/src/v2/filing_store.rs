//! `<state dir>/filings.json`: the messages without a place (ADR 0128), so a
//! restart loses nothing the user wrote.

use std::path::Path;

use muxa_protocol::v2::Filing;
use muxa_server::filing::Filings;
use serde::{Deserialize, Serialize};

use crate::records::lock::Lock;
use crate::routines::store::{StateError, read_json, write_json};

const ID: &str = "filings";
const VERSION: u32 = 1;
/// 20 messages of 8 KiB; JSON escapes may grow them.
const MAX_FILE: u64 = 4 << 20;

#[derive(Debug, Default, Serialize, Deserialize)]
struct FilingFile {
    #[serde(default)]
    version: u32,
    #[serde(default)]
    filings: Vec<Filing>,
}

/// Blocking. Without a state dir the messages are in memory only. A file
/// that cannot be read is left as it is, and new messages are refused.
pub fn open(state_dir: Option<&Path>) -> Filings {
    let Some(dir) = state_dir.map(Path::to_owned) else {
        return Filings::memory();
    };
    let read = read_json::<FilingFile>(&dir.join(format!("{ID}.json")), ID, MAX_FILE);
    match read {
        Ok(file) => Filings::new(
            file.map(|f| f.filings).unwrap_or_default(),
            Box::new(move |list| write(&dir, list).map_err(|e| e.to_string())),
        ),
        Err(e) => {
            tracing::error!(error = %e, "messages without a place cannot be read; they are off");
            let why = format!("{e}; move filings.json out of the state dir");
            Filings::new(Vec::new(), Box::new(move |_| Err(why.clone())))
        }
    }
}

fn write(dir: &Path, list: &[Filing]) -> Result<(), StateError> {
    super::thread_store::make_dir(dir)?;
    let _lock = Lock::acquire(dir, ID, true)?;
    let file = FilingFile {
        version: VERSION,
        filings: list.to_vec(),
    };
    write_json(dir, ID, &file, MAX_FILE)
}
