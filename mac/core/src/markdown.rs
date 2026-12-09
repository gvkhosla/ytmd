//! Generated Markdown. SQLite stays canonical; this file is a recoverable view,
//! byte-compatible with the CLI's `VIDEO_ID.md`.

use crate::captions::{self, normalize, timestamp, Cue};
use crate::chapters::public_chapters;
use crate::db::VideoRow;
use crate::error::{EngineError, Result};
use crate::ytdlp::video_id_pattern;
use regex::Regex;
use std::path::{Path, PathBuf};
use std::sync::OnceLock;

fn markdown_escape() -> &'static Regex {
    static ESCAPE: OnceLock<Regex> = OnceLock::new();
    ESCAPE.get_or_init(|| Regex::new(r"([\\`*_{}\[\]])").expect("markdown escape regex"))
}

fn escape_html(text: &str) -> String {
    text.replace('&', "&amp;")
        .replace('<', "&lt;")
        .replace('>', "&gt;")
}

fn json_scalar(value: Option<&str>) -> String {
    match value {
        None => "null".to_string(),
        Some(text) => serde_json::Value::String(text.to_string()).to_string(),
    }
}

/// Render one video's Markdown exactly as the CLI writes it.
pub fn markdown(row: &VideoRow) -> String {
    let mut lines: Vec<String> = vec!["---".to_string()];
    let meta: [(&str, String); 10] = [
        ("title", json_scalar(Some(&row.title))),
        ("id", json_scalar(Some(&row.id))),
        ("url", json_scalar(Some(&row.url))),
        ("channel", json_scalar(Some(&row.channel))),
        ("uploaded_at", json_scalar(Some(&row.uploaded_at))),
        (
            "duration_s",
            row.duration_s
                .map(|value| (value as i64).to_string())
                .unwrap_or_else(|| "null".to_string()),
        ),
        ("captions", json_scalar(Some(&row.captions))),
        ("lang", json_scalar(row.lang.as_deref())),
        ("ingested_at", json_scalar(Some(&row.ingested_at))),
        ("caption_format", json_scalar(Some(&row.caption_format))),
    ];
    for (key, value) in meta {
        lines.push(format!("{}: {}", key, value));
    }
    lines.push("source: youtube".to_string());
    lines.push("---".to_string());
    lines.push(String::new());
    lines.push(format!("# {}", normalize(&row.title)));
    lines.push(String::new());
    lines.push(row.url.clone());
    lines.push(String::new());

    let chapters = public_chapters(
        &row.id,
        row.chapters_json.as_deref(),
        &row.description,
        row.duration_s,
    );
    if !chapters.is_empty() {
        lines.push("## Chapters".to_string());
        lines.push(String::new());
        for chapter in &chapters {
            lines.push(format!(
                "[{}]({}) {}",
                timestamp(chapter.start),
                chapter.url,
                chapter.title
            ));
        }
        lines.push(String::new());
    }

    lines.push("## Transcript".to_string());
    lines.push(String::new());
    if row.caption_format == "legacy" {
        lines.push("> Imported from v0.1; timing is approximate and original caption data is unavailable. Re-ingest with --force to recover source captions.".to_string());
        lines.push(String::new());
    }
    let cues: Vec<Cue> = serde_json::from_str(&row.cues_json).unwrap_or_default();
    for passage in captions::passages(&cues) {
        // Escape Markdown punctuation so code notation stays visible when rendered.
        let escaped = escape_html(&passage.text);
        let text = markdown_escape().replace_all(&escaped, "\\$1");
        lines.push(format!(
            "[{}]({}) {}",
            timestamp(passage.start),
            crate::ytdlp::url_for(&row.id, Some(passage.start)),
            text
        ));
        lines.push(String::new());
    }
    lines.join("\n")
}

/// Write the generated Markdown atomically, replacing older slug filenames only
/// after the new file is in place.
pub fn write_markdown(root: &Path, row: &VideoRow) -> Result<PathBuf> {
    if !video_id_pattern().is_match(&row.id) {
        return Err(EngineError::new(
            "invalid_video",
            "Invalid stored video ID; refusing to write a filename.",
        ));
    }
    std::fs::create_dir_all(root)?;
    let path = root.join(format!("{}.md", row.id));
    // Unique per write and created exclusively: parallel saves of the same
    // video in one process must never share (and truncate) a temporary file.
    static COUNTER: std::sync::atomic::AtomicU64 = std::sync::atomic::AtomicU64::new(0);
    let temporary = root.join(format!(
        ".ytmd-{}-{}-{}.tmp",
        row.id,
        std::process::id(),
        COUNTER.fetch_add(1, std::sync::atomic::Ordering::Relaxed)
    ));
    {
        use std::io::Write;
        let mut file = std::fs::OpenOptions::new()
            .write(true)
            .create_new(true)
            .open(&temporary)?;
        file.write_all(markdown(row).as_bytes())?;
        file.sync_all()?;
    }
    std::fs::rename(&temporary, &path)?;
    if let Ok(entries) = std::fs::read_dir(root) {
        for entry in entries.flatten() {
            let name = entry.file_name().to_string_lossy().to_string();
            if name.starts_with(&format!("{}-", row.id)) && name.ends_with(".md") {
                let _ = std::fs::remove_file(entry.path());
            }
        }
    }
    Ok(path)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn sample() -> VideoRow {
        VideoRow {
            id: "DHjqpvDnNGE".to_string(),
            title: "JavaScript in 100 Seconds".to_string(),
            channel: "Fireship".to_string(),
            url: "https://www.youtube.com/watch?v=DHjqpvDnNGE".to_string(),
            uploaded_at: "2022-01-01".to_string(),
            duration_s: Some(100.0),
            description: "0:00 Intro\n0:30 Main".to_string(),
            captions: "manual".to_string(),
            lang: Some("en".to_string()),
            ingested_at: "2026-01-01T00:00:00.000000+00:00".to_string(),
            transcript: "[0:00] hello".to_string(),
            cues_json: r#"[{"start":0.0,"end":2.0,"text":"hello `world`"}]"#.to_string(),
            raw_captions: "{}".to_string(),
            caption_format: "json3".to_string(),
            chapters_json: None,
        }
    }

    #[test]
    fn front_matter_matches_cli_shape() {
        let text = markdown(&sample());
        assert!(text.starts_with("---\ntitle: \"JavaScript in 100 Seconds\"\n"));
        assert!(text.contains("\nsource: youtube\n---\n"));
        assert!(text.contains("# JavaScript in 100 Seconds"));
        assert!(text.contains("## Chapters"));
        assert!(text.contains("[0:00](https://www.youtube.com/watch?v=DHjqpvDnNGE&t=0s) Intro"));
    }

    #[test]
    fn transcript_escapes_code_notation_and_html() {
        let text = markdown(&sample());
        assert!(text.contains("hello \\`world\\`"));
    }

    #[test]
    fn writes_and_replaces_stale_slugs() {
        let root = std::env::temp_dir().join(format!("ytmd-md-{}", std::process::id()));
        std::fs::create_dir_all(&root).expect("create");
        std::fs::write(root.join("DHjqpvDnNGE-old-title.md"), b"stale").expect("seed");
        let path = write_markdown(&root, &sample()).expect("write");
        assert!(path.exists());
        assert!(!root.join("DHjqpvDnNGE-old-title.md").exists());
        let _ = std::fs::remove_dir_all(&root);
    }
}
