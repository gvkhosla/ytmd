//! ytmd engine: caption parsing, the local library, and lexical evidence
//! retrieval for the ytmd macOS app.
//!
//! This crate is the same engine the Python CLI implements, ported so the app
//! can be small and start instantly. SQLite stays canonical and schema
//! compatible; `~/ytmd/VIDEO_ID.md` is a generated view in both tools.

pub mod api;
pub mod brief;
pub mod captions;
pub mod chapters;
pub mod clock;
pub mod db;
pub mod error;
pub mod ffi;
pub mod markdown;
pub mod pyjson;
pub mod ytdlp;

pub const VERSION: &str = env!("CARGO_PKG_VERSION");

/// Run one JSON request document and return the JSON response document.
pub fn call(raw: &str) -> String {
    let response = api::run_json(raw);
    serde_json::to_string(&response).unwrap_or_else(|error| {
        format!(
            r#"{{"ok":false,"error":{{"code":"internal","message":"{}"}}}}"#,
            error
        )
    })
}
