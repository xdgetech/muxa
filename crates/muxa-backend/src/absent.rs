//! The backend of a host without a terminal server (ADR 0111): every call
//! fails with the reason, so the server still greets a client and answers
//! the requests that need no terminals, such as the host check.

use crate::{
    BackendError, Change, ChangeStream, Labels, Launch, Result, SessionBackend, Size, StreamEvent,
    TerminalId, TerminalInfo, TerminalStream,
};

#[derive(Debug, Clone)]
pub struct Absent {
    reason: String,
}

impl Absent {
    /// `reason` says why there is no terminal server, e.g. "hc is not installed".
    pub fn new(reason: impl Into<String>) -> Self {
        Absent {
            reason: reason.into(),
        }
    }

    fn fail<T>(&self, op: &'static str) -> Result<T> {
        Err(BackendError::failed(op, &self.reason))
    }
}

/// A stream that is never made: [`Absent`] fails before it would.
pub enum Never {}

impl TerminalStream for Never {
    async fn next(&mut self) -> Option<StreamEvent> {
        match *self {}
    }
    fn input(&self, _: &[u8]) -> Result<()> {
        match *self {}
    }
    fn resize(&self, _: Size) -> Result<()> {
        match *self {}
    }
    fn detach(&self) -> Result<()> {
        match *self {}
    }
}

impl ChangeStream for Never {
    async fn next(&mut self) -> Option<Result<Change>> {
        match *self {}
    }
}

impl SessionBackend for Absent {
    type Stream = Never;
    type Changes = Never;

    async fn list(&self) -> Result<Vec<TerminalInfo>> {
        self.fail("list")
    }
    async fn get(&self, _: &TerminalId) -> Result<TerminalInfo> {
        self.fail("get")
    }
    async fn run(&self, _: &Launch) -> Result<TerminalInfo> {
        self.fail("run")
    }
    async fn attach(&self, _: &TerminalId, _: Size, _: u32) -> Result<Never> {
        self.fail("attach")
    }
    async fn read(&self, _: &TerminalId, _: u32) -> Result<String> {
        self.fail("read")
    }
    async fn kill(&self, _: &TerminalId) -> Result<()> {
        self.fail("kill")
    }
    async fn remove(&self, _: &TerminalId) -> Result<()> {
        self.fail("remove")
    }
    async fn subscribe(&self, _: &Labels) -> Result<(Vec<TerminalInfo>, Never)> {
        self.fail("subscribe")
    }
}
