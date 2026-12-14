//! ytmd engine: caption parsing, the local library, lexical evidence
//! retrieval, and briefs, shared by the CLI and every app.
//!
//! SQLite stays canonical and schema compatible with the Python CLI;
//! `~/ytmd/VIDEO_ID.md` is a generated view in both tools.
//!
//! The `library` feature (on by default) adds everything that needs a file
//! system, SQLite, or a child process: the library, yt-dlp, Markdown export, the
//! JSON request API and the C ABI. Without it the crate is pure Rust (captions,
//! chapters, briefs, YouTube URLs) and builds for the web.

pub mod brief;
pub mod captions;
pub mod chapters;
pub mod clock;
pub mod error;
pub mod pyjson;
pub mod youtube;

#[cfg(feature = "library")]
pub mod api;
#[cfg(feature = "library")]
pub mod db;
#[cfg(feature = "library")]
pub mod ffi;
#[cfg(feature = "library")]
pub mod markdown;
#[cfg(feature = "library")]
pub mod ytdlp;

pub const VERSION: &str = env!("CARGO_PKG_VERSION");

/// Run one JSON request document and return the JSON response document.
#[cfg(feature = "library")]
pub fn call(raw: &str) -> String {
    let response = api::run_json(raw);
    serde_json::to_string(&response).unwrap_or_else(|error| {
        format!(
            r#"{{"ok":false,"error":{{"code":"internal","message":"{}"}}}}"#,
            error
        )
    })
}
