//! The muxa server's client sessions over protocol v2 (ADR 0067,
//! `protocol/PROTOCOL-v2.md`). It owns no tmux code; terminals come from a
//! [`muxa_backend::SessionBackend`]. It never logs terminal bytes.

mod attachment;
pub mod bot_talks;
mod close_thread;
pub mod filing;
pub mod holds;
mod inbox;
mod item_actions;
pub mod logins;
pub mod memory_settings;
pub mod message_images;
mod migrate;
mod on_purpose;
mod opened;
pub mod owners;
pub mod paused;
pub mod plan_runner;
pub mod plans;
mod projects;
pub mod reader;
mod ring;
mod session;
mod sessions;
mod shells;
mod stats;
mod task_actions;
mod task_items;
pub mod tasks;
pub mod threads;
pub mod typing;
mod uploads;
mod usage;
mod wire;
pub mod workspace_bot;

pub use logins::LoginLaunch;
pub use muxa_inbox::Inbox;
pub use paused::MemoryPaused;
pub use reader::ReaderOpen;
pub use session::{Config, PARK, ServeError, Services, serve};
pub use sessions::Sessions;
pub use task_items::watch_tasks;
pub use tasks::{
    DiskClean, DiskCleaned, DiskUnused, Host, Prepared, RoutineList, TaskError, TaskSpec, UnusedAsk,
};
