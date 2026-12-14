//! Briefs: the one-page read of a saved video that ytmd for Mac writes with
//! the user's own agent. Stored beside the library as `briefs/VIDEO_ID.json`
//! in the format of the Swift `Brief` type, which these types mirror field for
//! field so every app reads the same files.

use crate::error::{EngineError, Result};
use crate::youtube::video_id_pattern;
use serde::{Deserialize, Serialize};
use std::path::{Path, PathBuf};

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum Verdict {
    Watch,
    Skim,
    Skip,
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct Point {
    pub seconds: f64,
    pub title: String,
    pub detail: String,
    pub quote: String,
    /// The quote was found verbatim in the saved captions.
    pub verified: bool,
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Brief {
    #[serde(rename = "videoID")]
    pub video_id: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub verdict: Option<Verdict>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub gist: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub minutes: Option<i64>,
    pub summary: String,
    pub audience: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub start_at: Option<f64>,
    pub start_reason: String,
    pub points: Vec<Point>,
    pub caveats: Vec<String>,
    pub agent: String,
    pub created_at: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub truncated_at: Option<f64>,
    /// The style it was written in; kept as written, briefs before styles have none.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub style: Option<serde_json::Value>,
}

impl Brief {
    pub fn verified_count(&self) -> usize {
        self.points.iter().filter(|point| point.verified).count()
    }
}

pub fn briefs_dir(library: &Path) -> PathBuf {
    library.join("briefs")
}

/// The brief for one video, or `None` when it has none yet.
pub fn load(library: &Path, video_id: &str) -> Result<Option<Brief>> {
    if !video_id_pattern().is_match(video_id) {
        return Err(EngineError::new(
            "invalid_video",
            "Briefs are stored by exact 11-character video ID.",
        ));
    }
    let path = briefs_dir(library).join(format!("{}.json", video_id));
    let raw = match std::fs::read_to_string(&path) {
        Ok(raw) => raw,
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => return Ok(None),
        Err(error) => return Err(error.into()),
    };
    serde_json::from_str(&raw).map(Some).map_err(|error| {
        EngineError::new("invalid_brief", format!("{}: {}", path.display(), error))
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn reads_the_mac_app_format() {
        let dir = std::env::temp_dir().join(format!("ytmd-brief-{}", std::process::id()));
        std::fs::create_dir_all(briefs_dir(&dir)).unwrap();
        std::fs::write(
            briefs_dir(&dir).join("AAAAAAAAAAA.json"),
            r#"{"agent":"Pi","audience":"x","caveats":["c"],"createdAt":"2026-12-07T22:02:10Z","gist":"g","minutes":0,
               "points":[{"detail":"d","quote":"q","seconds":132.3,"title":"t","verified":true}],
               "startAt":239.12,"startReason":"r","summary":"s","verdict":"skip","videoID":"AAAAAAAAAAA"}"#,
        )
        .unwrap();
        let brief = load(&dir, "AAAAAAAAAAA").unwrap().unwrap();
        assert_eq!(brief.verdict, Some(Verdict::Skip));
        assert_eq!(brief.start_at, Some(239.12));
        assert_eq!(brief.verified_count(), 1);
        assert!(load(&dir, "BBBBBBBBBBB").unwrap().is_none());
        assert_eq!(load(&dir, "../x").unwrap_err().code, "invalid_video");
        let _ = std::fs::remove_dir_all(&dir);
    }
}
