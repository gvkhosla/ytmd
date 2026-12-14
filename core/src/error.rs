//! Error envelope shared by the CLI-compatible engine and the FFI boundary.
//!
//! Codes mirror the Python CLI so an agent or a person sees the same vocabulary
//! in the app as in `ytmd --json`.

use serde::{Deserialize, Serialize};

#[derive(Clone, Debug, Serialize, Deserialize, PartialEq)]
pub struct NextStep {
    pub action: String,
    pub command: String,
    pub ask: String,
}

impl NextStep {
    pub fn new(action: &str, command: &str, ask: &str) -> Self {
        Self {
            action: action.to_string(),
            command: command.to_string(),
            ask: ask.to_string(),
        }
    }
}

#[derive(Clone, Debug)]
pub struct EngineError {
    pub code: String,
    pub message: String,
    pub next: Vec<NextStep>,
}

impl EngineError {
    pub fn new(code: &str, message: impl Into<String>) -> Self {
        Self {
            code: code.to_string(),
            message: message.into(),
            next: Vec::new(),
        }
    }

    pub fn with_next(mut self, next: Vec<NextStep>) -> Self {
        self.next = next;
        self
    }

    pub fn io(message: impl Into<String>) -> Self {
        Self::new("io_error", message)
    }
}

impl std::fmt::Display for EngineError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(f, "{}: {}", self.code, self.message)
    }
}

impl std::error::Error for EngineError {}

#[cfg(feature = "library")]
impl From<rusqlite::Error> for EngineError {
    fn from(error: rusqlite::Error) -> Self {
        EngineError::new("database_error", error.to_string())
    }
}

impl From<std::io::Error> for EngineError {
    fn from(error: std::io::Error) -> Self {
        EngineError::io(error.to_string())
    }
}

pub type Result<T> = std::result::Result<T, EngineError>;
