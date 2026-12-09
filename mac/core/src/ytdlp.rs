//! YouTube input handling and the single yt-dlp dependency.
//!
//! The app never downloads media, never runs a user yt-dlp config, and never
//! touches browser cookies without an explicit choice from the person using it.

use crate::captions;
use crate::chapters;
use crate::clock::now_iso8601;
use crate::db::VideoRow;
use crate::error::{EngineError, NextStep, Result};
use regex::Regex;
use serde::{Deserialize, Serialize};
use std::collections::BTreeSet;
use std::io::Read;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::sync::mpsc;
use std::time::{Duration, Instant};

const HOSTS: [&str; 6] = [
    "youtube.com",
    "www.youtube.com",
    "m.youtube.com",
    "music.youtube.com",
    "youtu.be",
    "www.youtu.be",
];

pub fn video_id_pattern() -> &'static Regex {
    static ID: std::sync::OnceLock<Regex> = std::sync::OnceLock::new();
    ID.get_or_init(|| Regex::new(r"^[A-Za-z0-9_-]{11}$").expect("id regex"))
}

pub fn language_pattern() -> &'static Regex {
    static LANG: std::sync::OnceLock<Regex> = std::sync::OnceLock::new();
    LANG.get_or_init(|| Regex::new(r"^[A-Za-z0-9_-]+$").expect("lang regex"))
}

/// Canonical watch URL, optionally with a start offset in seconds.
pub fn url_for(key: &str, start: Option<f64>) -> String {
    let base = format!("https://www.youtube.com/watch?v={}", key);
    match start {
        None => base,
        Some(seconds) => format!("{}&t={}s", base, seconds.max(0.0) as i64),
    }
}

struct ParsedUrl {
    scheme: String,
    host: String,
    authority_has_extras: bool,
    path: String,
    query: Vec<(String, String)>,
}

fn parse_url(value: &str) -> Option<ParsedUrl> {
    let (scheme, rest) = value.split_once("://")?;
    let (authority, tail) = match rest.find('/') {
        Some(index) => (&rest[..index], &rest[index..]),
        None => (rest, ""),
    };
    if authority.is_empty() {
        return None;
    }
    let authority_has_extras = authority.contains('@') || authority.contains(':');
    let host = authority
        .rsplit('@')
        .next()
        .unwrap_or(authority)
        .split(':')
        .next()
        .unwrap_or("")
        .to_ascii_lowercase();
    let (path, query_text) = match tail.split_once('?') {
        Some((path, query)) => (path.to_string(), query.to_string()),
        None => (tail.to_string(), String::new()),
    };
    let query = query_text
        .split('&')
        .filter(|pair| !pair.is_empty())
        .filter_map(|pair| {
            let (key, value) = match pair.split_once('=') {
                Some((key, value)) => (key, value),
                None => (pair, ""),
            };
            Some((percent_decode(key), percent_decode(value)))
        })
        .collect();
    Some(ParsedUrl {
        scheme: scheme.to_ascii_lowercase(),
        host,
        authority_has_extras,
        path,
        query,
    })
}

fn percent_decode(value: &str) -> String {
    let bytes = value.as_bytes();
    let mut out = Vec::with_capacity(bytes.len());
    let mut index = 0;
    while index < bytes.len() {
        match bytes[index] {
            b'%' if index + 2 < bytes.len() => {
                let hex = std::str::from_utf8(&bytes[index + 1..index + 3])
                    .ok()
                    .and_then(|text| u8::from_str_radix(text, 16).ok());
                match hex {
                    Some(byte) => {
                        out.push(byte);
                        index += 3;
                    }
                    None => {
                        out.push(b'%');
                        index += 1;
                    }
                }
            }
            b'+' => {
                out.push(b' ');
                index += 1;
            }
            byte => {
                out.push(byte);
                index += 1;
            }
        }
    }
    String::from_utf8_lossy(&out).into_owned()
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
#[serde(rename_all = "snake_case")]
pub enum InputKind {
    Video,
    Collection,
}

/// Classify a pasted value exactly as the CLI does: bare ID, video URL, or a
/// playlist/channel that needs expansion.
pub fn classify_input(value: &str) -> Result<(InputKind, String)> {
    if video_id_pattern().is_match(value) {
        return Ok((InputKind::Video, value.to_string()));
    }
    let invalid = || {
        EngineError::new(
            "invalid_url",
            "Pass a YouTube video URL or 11-character video ID.",
        )
    };
    let parsed = parse_url(value).ok_or_else(invalid)?;
    if !matches!(parsed.scheme.as_str(), "https" | "http")
        || !HOSTS.contains(&parsed.host.as_str())
        || parsed.authority_has_extras
    {
        return Err(invalid());
    }
    let parts: Vec<&str> = parsed
        .path
        .trim_matches('/')
        .split('/')
        .filter(|part| !part.is_empty())
        .collect();
    let first_query = |name: &str| {
        parsed
            .query
            .iter()
            .find(|(key, _)| key == name)
            .map(|(_, value)| value.clone())
    };
    if matches!(parsed.host.as_str(), "youtu.be" | "www.youtu.be")
        && parts.len() == 1
        && video_id_pattern().is_match(parts[0])
    {
        return Ok((InputKind::Video, parts[0].to_string()));
    }
    if parsed.path == "/watch" {
        if let Some(key) = first_query("v") {
            if video_id_pattern().is_match(&key) {
                return Ok((InputKind::Video, key));
            }
        }
    }
    if parts.len() == 2
        && matches!(parts[0], "shorts" | "live" | "embed")
        && video_id_pattern().is_match(parts[1])
    {
        return Ok((InputKind::Video, parts[1].to_string()));
    }
    let is_collection = (parsed.path == "/playlist" && first_query("list").is_some())
        || parts.first().map_or(false, |part| {
            matches!(*part, "channel" | "c" | "user") || part.starts_with('@')
        });
    if is_collection {
        return Ok((InputKind::Collection, value.to_string()));
    }
    Err(EngineError::new(
        "invalid_url",
        "Pass a YouTube video, playlist, or channel URL.",
    ))
}

pub fn require_video_id(value: &str) -> Result<String> {
    let (kind, ident) = classify_input(value)?;
    if kind != InputKind::Video {
        return Err(EngineError::new(
            "invalid_url",
            "Pass a single video, not a channel or playlist.",
        ));
    }
    Ok(ident)
}

fn captions_next(key: Option<&str>) -> Vec<NextStep> {
    let video = match key {
        Some(key) if video_id_pattern().is_match(key) => key.to_string(),
        _ => "VIDEO_ID".to_string(),
    };
    let target = if video_id_pattern().is_match(&video) {
        url_for(&video, None)
    } else {
        "URL".to_string()
    };
    vec![
        NextStep::new(
            "import",
            &format!("ytmd import FILE --video {} --title \"Title\" --json", video),
            "If you already have VTT, JSON3, or SRT captions, import them. User-supplied captions are not publisher provenance.",
        ),
        NextStep::new(
            "cookies",
            &format!("ytmd add {} --cookies-from-browser BROWSER --json", target),
            "Ask the user before reading browser cookies. Cookies are not a guaranteed fix and are not a transcription fallback.",
        ),
    ]
}

/// Find yt-dlp: a configured path first, then PATH and common install
/// locations (a GUI app launched from Finder inherits a minimal PATH), then
/// the copy bundled inside ytmd.app. A Homebrew or pip yt-dlp starts fast and
/// is kept current by its owner; the bundled one is the fallback.
pub fn find_binary(override_path: Option<&str>) -> Result<PathBuf> {
    let mut directories: Vec<PathBuf> = Vec::new();
    if let Ok(path) = std::env::var("PATH") {
        directories.extend(std::env::split_paths(&path));
    }
    if let Some(home) = dirs_home() {
        directories.push(home.join(".local/bin"));
        directories.push(home.join(".pyenv/shims"));
    }
    directories.push(PathBuf::from("/opt/homebrew/bin"));
    directories.push(PathBuf::from("/usr/local/bin"));
    let bundled = std::env::current_exe()
        .ok()
        .and_then(|exe| bundled_binary(&exe));
    find_binary_in(override_path, bundled.as_deref(), &directories)
}

/// `ytmd.app/Contents/Resources/yt-dlp/yt-dlp` (the onedir build, beside its
/// `_internal/`) when `exe` is the app's own `Contents/MacOS` binary; see
/// scripts/build_app.sh.
pub fn bundled_binary(exe: &Path) -> Option<PathBuf> {
    let macos = exe.parent()?;
    if macos.file_name()? != "MacOS" {
        return None;
    }
    Some(macos.parent()?.join("Resources/yt-dlp/yt-dlp"))
}

fn find_binary_in(
    override_path: Option<&str>,
    bundled: Option<&Path>,
    directories: &[PathBuf],
) -> Result<PathBuf> {
    if let Some(path) = override_path {
        let trimmed = path.trim();
        if !trimmed.is_empty() {
            let candidate = PathBuf::from(trimmed);
            if is_executable(&candidate) {
                return Ok(candidate);
            }
            return Err(EngineError::new(
                "missing_dependency",
                format!("The configured yt-dlp path is not executable: {}", trimmed),
            ));
        }
    }
    for directory in directories {
        let candidate = directory.join("yt-dlp");
        if is_executable(&candidate) {
            return Ok(candidate);
        }
    }
    if let Some(candidate) = bundled {
        if is_executable(candidate) {
            return Ok(candidate.to_path_buf());
        }
    }
    Err(EngineError::new(
        "missing_dependency",
        "yt-dlp was not found. Install it with `brew install yt-dlp`, or set the yt-dlp path in Settings.",
    ))
}

fn dirs_home() -> Option<PathBuf> {
    std::env::var_os("HOME").map(PathBuf::from)
}

fn is_executable(path: &Path) -> bool {
    use std::os::unix::fs::PermissionsExt;
    std::fs::metadata(path)
        .map(|meta| meta.is_file() && meta.permissions().mode() & 0o111 != 0)
        .unwrap_or(false)
}

pub struct YtDlp {
    pub binary: PathBuf,
}

/// One entry of an expanded playlist or channel.
#[derive(Debug, Clone, Serialize)]
pub struct PlaylistEntry {
    pub id: String,
    pub title: Option<String>,
}

#[derive(Debug, Serialize, Deserialize)]
pub struct BatchItem {
    pub url: String,
    pub status: String,
    pub video: Option<VideoRow>,
    pub error: Option<serde_json::Value>,
}

impl YtDlp {
    pub fn new(binary: PathBuf) -> Self {
        Self { binary }
    }

    /// Run yt-dlp with the CLI's exact safety flags. Captured output is read on
    /// separate threads so a large JSON dump cannot deadlock on a full pipe.
    pub fn run(&self, args: &[String], allow_playlist: bool, timeout_secs: u64) -> Result<String> {
        let mut command = Command::new(&self.binary);
        command
            .arg("--ignore-config")
            .arg(if allow_playlist {
                "--yes-playlist"
            } else {
                "--no-playlist"
            })
            .args([
                "--skip-download",
                "--no-progress",
                "--socket-timeout",
                "15",
                "--retries",
                "2",
                "--extractor-retries",
                "1",
                "--ignore-no-formats-error",
            ])
            .args(args)
            .stdin(Stdio::null())
            .stdout(Stdio::piped())
            .stderr(Stdio::piped());
        let (status, out, err) = run_bounded(&mut command, timeout_secs).map_err(|error| {
            if error.code == "missing_dependency" {
                EngineError::new(
                    "missing_dependency",
                    format!("Could not run yt-dlp ({}): {}", self.binary.display(), error.message),
                )
            } else {
                error
            }
        })?;
        if !status.success() {
            let detail = if err.trim().is_empty() {
                out.trim().to_string()
            } else {
                err.trim().to_string()
            };
            return Err(ytdlp_error(&detail));
        }
        Ok(out)
    }

    fn json(&self, args: &[String], allow_playlist: bool) -> Result<serde_json::Value> {
        let raw = self.run(args, allow_playlist, 180)?;
        serde_json::from_str(&raw).map_err(|_| {
            EngineError::new("download_failed", "YouTube returned unreadable metadata.")
        })
    }

    /// `yt-dlp --version`, bounded: a hung or wedged binary must not stall
    /// the doctor (and with it every library refresh).
    pub fn version(&self) -> Option<String> {
        let mut command = Command::new(&self.binary);
        command.args(["--ignore-config", "--version"]);
        let (status, out, _) = run_bounded(&mut command, VERSION_TIMEOUT_SECS).ok()?;
        if !status.success() {
            return None;
        }
        let text = out.trim().to_string();
        if text.is_empty() {
            None
        } else {
            Some(text)
        }
    }

    /// Expand a playlist or channel into at most `limit` entries.
    pub fn playlist_entries(
        &self,
        url: &str,
        limit: usize,
        browser: Option<&str>,
    ) -> Result<Vec<PlaylistEntry>> {
        let mut args: Vec<String> = vec![
            "--flat-playlist".into(),
            "--playlist-end".into(),
            limit.to_string(),
            "--dump-single-json".into(),
        ];
        if let Some(browser) = browser {
            args.push("--cookies-from-browser".into());
            args.push(browser.to_string());
        }
        args.push("--".into());
        args.push(url.to_string());
        let info = self.json(&args, true)?;
        let type_name = info
            .get("_type")
            .and_then(|value| value.as_str())
            .unwrap_or("");
        if type_name != "playlist" && type_name != "multi_video" {
            let key = info
                .get("id")
                .and_then(|value| value.as_str())
                .unwrap_or("");
            if video_id_pattern().is_match(key) {
                return Ok(vec![PlaylistEntry {
                    id: key.to_string(),
                    title: None,
                }]);
            }
            return Err(EngineError::new(
                "invalid_collection",
                "Pass a playlist or channel URL, or a single video.",
            ));
        }
        let mut found: Vec<PlaylistEntry> = Vec::new();
        let mut seen: BTreeSet<String> = BTreeSet::new();
        if let Some(entries) = info.get("entries").and_then(|value| value.as_array()) {
            for entry in entries {
                let key = entry
                    .get("id")
                    .and_then(|value| value.as_str())
                    .unwrap_or("");
                if video_id_pattern().is_match(key) && seen.insert(key.to_string()) {
                    found.push(PlaylistEntry {
                        id: key.to_string(),
                        title: entry
                            .get("title")
                            .and_then(|value| value.as_str())
                            .map(|text| text.to_string()),
                    });
                }
                if found.len() >= limit {
                    break;
                }
            }
        }
        Ok(found)
    }

    /// Fetch metadata and exactly one caption track for a single video.
    ///
    /// Usually one yt-dlp run: metadata is dumped while the likely tracks
    /// (preferred languages and original-language automatic tracks) are
    /// written to a temp folder. The track is still chosen from the metadata
    /// with `choose_track`, exactly as the CLI does, and a written file is used
    /// only when it is that track from that source; otherwise the CLI's
    /// second, single-track request is made. If the combined run fails as a
    /// download error, the CLI's two requests are made instead; a rate limit
    /// fails the save without further requests.
    pub fn fetch(
        &self,
        key: &str,
        language: Option<&str>,
        browser: Option<&str>,
    ) -> Result<VideoRow> {
        let workdir = temp_dir(key);
        std::fs::create_dir_all(&workdir)?;
        let guard = TempGuard(workdir.clone());
        let output = workdir
            .join("captions.%(ext)s")
            .to_string_lossy()
            .to_string();
        let mut combined_args: Vec<String> = vec![
            "--dump-single-json".into(),
            "--no-simulate".into(),
            "--write-subs".into(),
            "--write-auto-subs".into(),
            "--sub-langs".into(),
            likely_sub_langs(language),
            "--sub-format".into(),
            "json3/vtt".into(),
            "-o".into(),
            output.clone(),
        ];
        let mut meta_args: Vec<String> = vec!["--dump-single-json".into()];
        if let Some(browser) = browser {
            for args in [&mut combined_args, &mut meta_args] {
                args.push("--cookies-from-browser".into());
                args.push(browser.to_string());
            }
        }
        for args in [&mut combined_args, &mut meta_args] {
            args.push("--".into());
            args.push(url_for(key, None));
        }
        let (info, prefetched) = match self.json(&combined_args, false) {
            Ok(info) => (info, true),
            // An extra track can fail where the CLI's single-track request
            // would not; redo it the CLI's way. A rate limit is returned as
            // is: more requests right after a 429 only extend it.
            Err(error) if error.code == "download_failed" => {
                clear_dir(&workdir)?;
                (self.json(&meta_args, false)?, false)
            }
            Err(error) => return Err(error),
        };
        if info.get("id").and_then(|value| value.as_str()) != Some(key)
            || info.get("_type").and_then(|value| value.as_str()) == Some("playlist")
        {
            return Err(EngineError::new(
                "invalid_video",
                "YouTube returned an unexpected video.",
            ));
        }
        require_available(&info, key)?;
        let (lang, source) = choose_track(&info, language)?;
        let chosen = if prefetched {
            prefetched_track(&info, &workdir, &lang, &source)
        } else {
            None
        };
        let file = match chosen {
            Some(file) => file,
            None => {
                clear_dir(&workdir)?;
                let mut caption_args: Vec<String> = vec![
                    if source == "manual" {
                        "--write-subs".into()
                    } else {
                        "--write-auto-subs".into()
                    },
                    "--sub-langs".into(),
                    lang.clone(),
                    "--sub-format".into(),
                    "json3/vtt".into(),
                    "--no-simulate".into(),
                    "-o".into(),
                    output,
                ];
                if let Some(browser) = browser {
                    caption_args.push("--cookies-from-browser".into());
                    caption_args.push(browser.to_string());
                }
                caption_args.push("--".into());
                caption_args.push(url_for(key, None));
                self.run(&caption_args, false, 180)?;
                let mut files = caption_files(&workdir)?;
                if files.len() != 1 {
                    return Err(EngineError::new(
                        "captions_unavailable",
                        "Expected one caption file; none or multiple were returned. Update yt-dlp and retry.",
                    )
                    .with_next(captions_next(Some(key))));
                }
                files.remove(0)
            }
        };
        let raw = std::fs::read_to_string(&file)?;
        let format = file
            .extension()
            .and_then(|ext| ext.to_str())
            .unwrap_or("vtt")
            .to_string();
        let cues = if format == "json3" {
            captions::parse_json3(&raw)?
        } else {
            captions::parse_vtt(&raw)?
        };
        drop(guard);
        if cues.is_empty() {
            return Err(EngineError::new(
                "invalid_captions",
                "YouTube returned empty captions.",
            ));
        }
        let uploaded = info
            .get("upload_date")
            .and_then(|value| value.as_str())
            .unwrap_or("")
            .to_string();
        let uploaded_at = if uploaded.len() == 8 && uploaded.chars().all(|c| c.is_ascii_digit()) {
            format!("{}-{}-{}", &uploaded[..4], &uploaded[4..6], &uploaded[6..])
        } else {
            uploaded
        };
        let description = info
            .get("description")
            .and_then(|value| value.as_str())
            .unwrap_or("")
            .to_string();
        let duration = info.get("duration").and_then(|value| value.as_f64());
        let chapters = chapters::chapters_from_player(&info, &description, duration);
        let title = info
            .get("title")
            .and_then(|value| value.as_str())
            .map(|value| value.to_string())
            .unwrap_or_else(|| key.to_string());
        let channel = info
            .get("channel")
            .or_else(|| info.get("uploader"))
            .and_then(|value| value.as_str())
            .unwrap_or("")
            .to_string();
        Ok(VideoRow {
            id: key.to_string(),
            title,
            channel,
            url: url_for(key, None),
            uploaded_at,
            duration_s: duration,
            description,
            captions: source.to_string(),
            lang: Some(lang),
            ingested_at: now_iso8601(),
            transcript: captions::transcript(&cues),
            cues_json: serde_json::to_string(&cues).unwrap_or_else(|_| "[]".to_string()),
            raw_captions: raw,
            caption_format: format,
            chapters_json: if chapters.is_empty() {
                None
            } else {
                serde_json::to_string(&chapters).ok()
            },
        })
    }
}

struct TempGuard(PathBuf);

impl Drop for TempGuard {
    fn drop(&mut self) {
        let _ = std::fs::remove_dir_all(&self.0);
    }
}

fn temp_dir(key: &str) -> PathBuf {
    let stamp = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|value| value.as_nanos())
        .unwrap_or(0);
    std::env::temp_dir().join(format!("ytmd-{}-{}-{}", key, std::process::id(), stamp))
}

/// The `--sub-langs` asked for in the combined run: the languages
/// `choose_track` prefers, plus original-language automatic tracks.
fn likely_sub_langs(language: Option<&str>) -> String {
    match language {
        Some(language) => format!("{0},{0}-orig", language),
        None => "en,en-US,en-GB,en-orig,.*-orig".to_string(),
    }
}

fn caption_files(dir: &Path) -> Result<Vec<PathBuf>> {
    let mut files: Vec<PathBuf> = std::fs::read_dir(dir)?
        .filter_map(|entry| entry.ok().map(|entry| entry.path()))
        .filter(|path| {
            matches!(
                path.extension().and_then(|ext| ext.to_str()),
                Some("json3") | Some("vtt")
            )
        })
        .collect();
    files.sort();
    Ok(files)
}

fn clear_dir(dir: &Path) -> Result<()> {
    let _ = std::fs::remove_dir_all(dir);
    std::fs::create_dir_all(dir)?;
    Ok(())
}

/// The file the combined run wrote for the chosen track, only when yt-dlp
/// reports it came from the same source (publisher or automatic) that
/// `choose_track` picked; a language can have both.
fn prefetched_track(
    info: &serde_json::Value,
    dir: &Path,
    lang: &str,
    source: &str,
) -> Option<PathBuf> {
    let requested = info.get("requested_subtitles")?.get(lang)?;
    let url = requested.get("url")?.as_str()?;
    let ext = requested.get("ext")?.as_str()?;
    if !matches!(ext, "json3" | "vtt") {
        return None;
    }
    let field = if source == "manual" {
        "subtitles"
    } else {
        "automatic_captions"
    };
    let same_source = info
        .get(field)
        .and_then(|tracks| tracks.get(lang))
        .and_then(|formats| formats.as_array())
        .map_or(false, |formats| {
            formats
                .iter()
                .any(|format| format.get("url").and_then(|value| value.as_str()) == Some(url))
        });
    if !same_source {
        return None;
    }
    let path = dir.join(format!("captions.{}.{}", lang, ext));
    path.is_file().then_some(path)
}

pub fn ytdlp_error(detail: &str) -> EngineError {
    let lower = detail.to_lowercase();
    if detail.contains("429") || lower.contains("too many requests") {
        return EngineError::new("rate_limited", "YouTube rate-limited this request. Wait before retrying; cookies are not a guaranteed fix.");
    }
    if [
        "sign in",
        "login",
        "cookies",
        "private video",
        "confirm your age",
    ]
    .iter()
    .any(|needle| lower.contains(needle))
    {
        return EngineError::new(
            "authentication_required",
            "YouTube requires authentication. If you consent to browser-cookie access, enable it for this import.",
        );
    }
    if [
        "this video is unavailable",
        "video unavailable",
        "has been removed",
        "has been deleted",
        "video does not exist",
    ]
    .iter()
    .any(|needle| lower.contains(needle))
    {
        return EngineError::new(
            "video_unavailable",
            "This YouTube video is unavailable. It may have been deleted, or the ID is wrong.",
        );
    }
    let tail: String = {
        let chars: Vec<char> = detail.chars().collect();
        let start = chars.len().saturating_sub(1500);
        chars[start..].iter().collect()
    };
    EngineError::new(
        "download_failed",
        if tail.trim().is_empty() {
            "yt-dlp failed.".to_string()
        } else {
            tail
        },
    )
}

fn require_available(info: &serde_json::Value, key: &str) -> Result<()> {
    let availability = info
        .get("availability")
        .and_then(|value| value.as_str())
        .unwrap_or("")
        .to_lowercase();
    let title = info
        .get("title")
        .and_then(|value| value.as_str())
        .unwrap_or("")
        .trim()
        .to_string();
    let lower_title = title.to_lowercase();
    let auth = || {
        EngineError::new(
            "authentication_required",
            "YouTube requires authentication. If you consent to browser-cookie access, enable it for this import.",
        )
    };
    if matches!(
        availability.as_str(),
        "private" | "premium_only" | "subscriber_only" | "needs_auth"
    ) || lower_title == "[private video]"
    {
        return Err(auth());
    }
    let stub = title == format!("youtube video #{}", key)
        || matches!(
            lower_title.as_str(),
            "[deleted video]" | "[unavailable video]"
        );
    let has_channel = info
        .get("channel")
        .and_then(|value| value.as_str())
        .map_or(false, |value| !value.is_empty())
        || info
            .get("uploader")
            .and_then(|value| value.as_str())
            .map_or(false, |value| !value.is_empty());
    let missing = info.get("duration").map_or(true, |value| value.is_null()) && !has_channel;
    let has_content = ["formats", "subtitles", "automatic_captions", "live_status"]
        .iter()
        .any(|field| {
            info.get(*field).map_or(false, |value| match value {
                serde_json::Value::Null => false,
                serde_json::Value::Array(items) => !items.is_empty(),
                serde_json::Value::Object(map) => !map.is_empty(),
                serde_json::Value::String(text) => !text.is_empty(),
                _ => true,
            })
        });
    if availability == "unavailable" || (stub && missing && !has_content) {
        return Err(EngineError::new(
            "video_unavailable",
            "This YouTube video is unavailable. It may have been deleted, or the ID is wrong.",
        ));
    }
    Ok(())
}

fn track_has_captions(formats: &serde_json::Value) -> bool {
    formats
        .as_array()
        .map(|items| {
            items.iter().any(|format| {
                matches!(
                    format.get("ext").and_then(|value| value.as_str()),
                    Some("json3") | Some("vtt")
                )
            })
        })
        .unwrap_or(false)
}

/// Pick one usable track: manual before automatic, requested language before
/// English before an original-language track, never an arbitrary translation.
pub fn choose_track(info: &serde_json::Value, language: Option<&str>) -> Result<(String, String)> {
    let manual = info.get("subtitles");
    let auto = info.get("automatic_captions");
    let mut candidates: Vec<(String, &'static str)> = Vec::new();
    for (source, tracks) in [("manual", manual), ("auto", auto)] {
        let Some(map) = tracks.and_then(|value| value.as_object()) else {
            continue;
        };
        for (lang, formats) in map {
            if lang == "live_chat"
                || !language_pattern().is_match(lang)
                || !track_has_captions(formats)
            {
                continue;
            }
            candidates.push((lang.clone(), source));
        }
    }
    let preferred: Vec<String> = match language {
        Some(language) => vec![language.to_string(), format!("{}-orig", language)],
        None => vec![
            "en".into(),
            "en-US".into(),
            "en-GB".into(),
            "en-orig".into(),
        ],
    };
    if let Some(language) = language {
        candidates
            .retain(|(lang, _)| preferred.iter().any(|item| item == lang) || lang == language);
    }
    let video_language = info
        .get("language")
        .and_then(|value| value.as_str())
        .unwrap_or("")
        .to_string();
    candidates.retain(|(lang, source)| {
        *source == "manual"
            || preferred.iter().any(|item| item == lang)
            || lang.ends_with("-orig")
            || *lang == video_language
    });
    if candidates.is_empty() {
        let mut available: Vec<String> = manual
            .and_then(|value| value.as_object())
            .map(|map| map.keys().cloned().collect())
            .unwrap_or_default();
        if let Some(map) = auto.and_then(|value| value.as_object()) {
            available.extend(map.keys().filter(|key| key.ends_with("-orig")).cloned());
        }
        available.sort();
        available.dedup();
        let listing = if available.is_empty() {
            "none".to_string()
        } else {
            available.join(", ")
        };
        let message = format!(
            "No suitable captions{}. Available original/manual tracks: {}. Caption-less videos are not supported.",
            language.map(|value| format!(" for {}", value)).unwrap_or_default(),
            listing
        );
        return Err(
            EngineError::new("captions_unavailable", message).with_next(captions_next(
                info.get("id").and_then(|value| value.as_str()),
            )),
        );
    }
    candidates.sort_by_key(|(lang, source)| {
        (
            if preferred.iter().any(|item| item == lang) {
                0
            } else {
                1
            },
            if *source == "manual" { 0 } else { 1 },
            if lang.ends_with("-orig") { 0 } else { 1 },
            preferred
                .iter()
                .position(|item| item == lang)
                .map(|value| value as i64)
                .unwrap_or(99),
            lang.clone(),
        )
    });
    let (lang, source) = candidates.into_iter().next().expect("candidate");
    Ok((lang, source.to_string()))
}


/// The first run of a bundled onedir yt-dlp can take ~12 s while macOS
/// scans it; anything past this is hung.
const VERSION_TIMEOUT_SECS: u64 = 30;

/// Runs `command` in its own process group with stdin closed, draining both
/// pipes on threads (yt-dlp can print more than a pipe buffer). The deadline
/// covers the process *and* draining its output: on timeout, or when the
/// launcher exits but a descendant still holds the pipes, the whole group is
/// killed, so no yt-dlp worker outlives the call.
fn run_bounded(
    command: &mut Command,
    timeout_secs: u64,
) -> Result<(std::process::ExitStatus, String, String)> {
    use std::os::unix::process::CommandExt;
    command
        .stdin(Stdio::null())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .process_group(0);
    let mut child = command
        .spawn()
        .map_err(|error| EngineError::new("missing_dependency", error.to_string()))?;
    let group = child.id() as i32;
    let kill_group = || unsafe {
        libc_kill(-group, 9);
    };
    let (sender, receiver) = mpsc::channel();
    let streams: [(&'static str, Option<Box<dyn Read + Send>>); 2] = [
        ("stdout", child.stdout.take().map(|s| Box::new(s) as Box<dyn Read + Send>)),
        ("stderr", child.stderr.take().map(|s| Box::new(s) as Box<dyn Read + Send>)),
    ];
    for (label, stream) in streams {
        let sender = sender.clone();
        std::thread::spawn(move || {
            let mut bytes = Vec::new();
            if let Some(mut handle) = stream {
                let _ = handle.read_to_end(&mut bytes);
            }
            let _ = sender.send((label, String::from_utf8_lossy(&bytes).into_owned()));
        });
    }
    drop(sender);
    let deadline = Instant::now() + Duration::from_secs(timeout_secs);
    let timed_out = || {
        EngineError::new("timeout", "YouTube request timed out. Try again later.")
    };
    let status = loop {
        match child.try_wait() {
            Ok(Some(status)) => break status,
            Ok(None) if Instant::now() >= deadline => {
                kill_group();
                let _ = child.wait();
                return Err(timed_out());
            }
            Ok(None) => std::thread::sleep(Duration::from_millis(50)),
            Err(error) => {
                kill_group();
                let _ = child.wait();
                return Err(EngineError::io(error.to_string()));
            }
        }
    };
    let (mut out, mut err) = (String::new(), String::new());
    for _ in 0..2 {
        let remaining = deadline.saturating_duration_since(Instant::now());
        match receiver.recv_timeout(remaining.max(Duration::from_millis(1))) {
            Ok(("stdout", text)) => out = text,
            Ok((_, text)) => err = text,
            Err(_) => {
                // The launcher exited but something it started still holds
                // the pipes; end the group so the reader threads finish.
                kill_group();
                return Err(timed_out());
            }
        }
    }
    Ok((status, out, err))
}

extern "C" {
    #[link_name = "kill"]
    fn libc_kill(pid: i32, signal: i32) -> i32;
}

#[cfg(test)]
mod tests {
    use super::*;

    fn script(name: &str, body: &str) -> PathBuf {
        use std::os::unix::fs::PermissionsExt;
        let dir = std::env::temp_dir().join(format!("ytmd-bounded-{}-{}", name, std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let path = dir.join("yt-dlp");
        std::fs::write(&path, format!("#!/bin/sh\n{}\n", body)).unwrap();
        std::fs::set_permissions(&path, std::fs::Permissions::from_mode(0o755)).unwrap();
        path
    }

    #[test]
    fn bounded_run_times_out_a_hung_binary() {
        let path = script("hang", "sleep 30");
        let started = Instant::now();
        let error = run_bounded(&mut Command::new(&path), 1).expect_err("hung");
        assert_eq!(error.code, "timeout");
        assert!(started.elapsed() < Duration::from_secs(5));
    }

    #[test]
    fn bounded_run_kills_descendants_that_keep_the_pipes_open() {
        let marker = std::env::temp_dir().join(format!("ytmd-orphan-{}", std::process::id()));
        let _ = std::fs::remove_file(&marker);
        // The launcher exits at once; its child keeps stdout open, then
        // would write a marker if it survived.
        let path = script(
            "orphan",
            &format!("(sleep 3; touch '{}') & echo started", marker.display()),
        );
        let started = Instant::now();
        let error = run_bounded(&mut Command::new(&path), 1).expect_err("descendant held pipes");
        assert_eq!(error.code, "timeout");
        assert!(started.elapsed() < Duration::from_secs(3));
        std::thread::sleep(Duration::from_secs(3));
        assert!(!marker.exists(), "the descendant must be killed with the group");
    }

    #[test]
    fn bounded_run_returns_output_and_version_is_bounded() {
        let path = script("ok", "echo 2026.12.06");
        let (status, out, _) = run_bounded(&mut Command::new(&path), 5).expect("runs");
        assert!(status.success());
        assert_eq!(out.trim(), "2026.12.06");
    }


    #[test]
    fn classifies_ids_and_urls() {
        assert_eq!(classify_input("DHjqpvDnNGE").expect("id").1, "DHjqpvDnNGE");
        assert_eq!(
            classify_input("https://youtu.be/DHjqpvDnNGE?t=30")
                .expect("short")
                .1,
            "DHjqpvDnNGE"
        );
        assert_eq!(
            classify_input("https://www.youtube.com/watch?v=DHjqpvDnNGE&list=PL1")
                .expect("watch")
                .1,
            "DHjqpvDnNGE"
        );
        assert_eq!(
            classify_input("https://www.youtube.com/shorts/DHjqpvDnNGE")
                .expect("shorts")
                .1,
            "DHjqpvDnNGE"
        );
        assert!(matches!(
            classify_input("https://www.youtube.com/@someone")
                .expect("channel")
                .0,
            InputKind::Collection
        ));
        assert_eq!(
            classify_input("https://evil.example/watch?v=DHjqpvDnNGE")
                .expect_err("host")
                .code,
            "invalid_url"
        );
        assert_eq!(
            classify_input("https://user:pass@youtube.com/watch?v=DHjqpvDnNGE")
                .expect_err("userinfo")
                .code,
            "invalid_url"
        );
    }

    #[test]
    fn urls_match_the_cli() {
        assert_eq!(
            url_for("DHjqpvDnNGE", None),
            "https://www.youtube.com/watch?v=DHjqpvDnNGE"
        );
        assert_eq!(
            url_for("DHjqpvDnNGE", Some(75.4)),
            "https://www.youtube.com/watch?v=DHjqpvDnNGE&t=75s"
        );
    }

    #[test]
    fn track_choice_prefers_manual_then_english() {
        let info = serde_json::json!({
            "subtitles": {"de": [{"ext": "json3"}]},
            "automatic_captions": {"en": [{"ext": "vtt"}], "fr": [{"ext": "vtt"}]}
        });
        assert_eq!(
            choose_track(&info, None).expect("track"),
            ("en".to_string(), "auto".to_string())
        );
        assert_eq!(
            choose_track(&info, Some("de")).expect("track"),
            ("de".to_string(), "manual".to_string())
        );
    }

    #[test]
    fn missing_captions_reports_available_tracks() {
        let info = serde_json::json!({"id": "DHjqpvDnNGE", "subtitles": {"de": [{"ext": "vtt"}]}, "automatic_captions": {"fr": [{"ext": "vtt"}]}});
        let error = choose_track(&info, Some("ja")).expect_err("no track");
        assert_eq!(error.code, "captions_unavailable");
        assert!(error.message.contains("de"));
        assert_eq!(error.next.len(), 2);
    }

    #[test]
    fn error_mapping_matches_cli_codes() {
        assert_eq!(
            ytdlp_error("ERROR: 429 Too Many Requests").code,
            "rate_limited"
        );
        assert_eq!(
            ytdlp_error("ERROR: Sign in to confirm your age").code,
            "authentication_required"
        );
        assert_eq!(
            ytdlp_error("ERROR: This video is unavailable").code,
            "video_unavailable"
        );
        assert_eq!(ytdlp_error("ERROR: something else").code, "download_failed");
    }

    #[test]
    fn binary_discovery_prefers_configured_then_path_then_bundled() {
        use std::os::unix::fs::PermissionsExt;
        let root = temp_dir("FINDBINARY1");
        let guard = TempGuard(root.clone());
        let make = |relative: &str| {
            let path = root.join(relative);
            std::fs::create_dir_all(path.parent().expect("parent")).expect("dir");
            std::fs::write(&path, b"#!/bin/sh\n").expect("write");
            std::fs::set_permissions(&path, std::fs::Permissions::from_mode(0o755)).expect("chmod");
            path
        };
        let configured = make("chosen/yt-dlp");
        let app_exe = root.join("ytmd.app/Contents/MacOS/ytmd");
        let bundled = bundled_binary(&app_exe).expect("bundled path");
        assert_eq!(
            bundled,
            root.join("ytmd.app/Contents/Resources/yt-dlp/yt-dlp")
        );
        make("ytmd.app/Contents/Resources/yt-dlp/yt-dlp");
        let on_path = make("brew/yt-dlp");
        let path_dirs = vec![root.join("empty"), root.join("brew")];
        let configured_text = configured.to_string_lossy().to_string();
        assert_eq!(
            find_binary_in(Some(&configured_text), Some(&bundled), &path_dirs).expect("configured"),
            configured
        );
        assert_eq!(
            find_binary_in(Some("  "), Some(&bundled), &path_dirs).expect("path"),
            on_path
        );
        assert_eq!(
            find_binary_in(None, Some(&bundled), &[root.join("empty")]).expect("bundled"),
            bundled
        );
        let missing_bundle = root.join("other.app/Contents/Resources/yt-dlp/yt-dlp");
        assert_eq!(
            find_binary_in(None, Some(&missing_bundle), &[root.join("empty")])
                .expect_err("nothing")
                .code,
            "missing_dependency"
        );
        assert_eq!(
            find_binary_in(Some("/nonexistent/yt-dlp"), Some(&bundled), &path_dirs)
                .expect_err("bad configured path")
                .code,
            "missing_dependency"
        );
        assert!(bundled_binary(&root.join("target/release/ytmd")).is_none());
        drop(guard);
    }

    #[test]
    fn combined_run_uses_only_the_chosen_track_from_the_chosen_source() {
        assert_eq!(likely_sub_langs(None), "en,en-US,en-GB,en-orig,.*-orig");
        assert_eq!(likely_sub_langs(Some("de")), "de,de-orig");
        let dir = temp_dir("PREFETCHED1");
        let guard = TempGuard(dir.clone());
        std::fs::create_dir_all(&dir).expect("dir");
        std::fs::write(dir.join("captions.en.json3"), b"{}").expect("write");
        let info = serde_json::json!({
            "subtitles": {"en": [{"ext": "json3", "url": "https://x/manual-en"}]},
            "automatic_captions": {"en": [{"ext": "json3", "url": "https://x/auto-en"}]},
            "requested_subtitles": {"en": {"ext": "json3", "url": "https://x/manual-en"}}
        });
        let (lang, source) = choose_track(&info, None).expect("track");
        assert_eq!((lang.as_str(), source.as_str()), ("en", "manual"));
        assert_eq!(
            prefetched_track(&info, &dir, &lang, &source),
            Some(dir.join("captions.en.json3"))
        );
        // The written file is the publisher track; an automatic choice refetches.
        assert_eq!(prefetched_track(&info, &dir, "en", "auto"), None);
        // Not requested or not written: the second request is made.
        assert_eq!(prefetched_track(&info, &dir, "fr", "manual"), None);
        std::fs::remove_file(dir.join("captions.en.json3")).expect("remove");
        assert_eq!(prefetched_track(&info, &dir, "en", "manual"), None);
        drop(guard);
    }

    #[test]
    fn rate_limited_combined_run_makes_no_further_requests() {
        use std::os::unix::fs::PermissionsExt;
        let root = temp_dir("RATELIMIT01");
        let guard = TempGuard(root.clone());
        std::fs::create_dir_all(&root).expect("dir");
        let log = root.join("calls.log");
        let script = root.join("yt-dlp");
        std::fs::write(
            &script,
            format!(
                "#!/bin/sh\necho call >> '{}'\necho 'ERROR: HTTP Error 429: Too Many Requests' >&2\nexit 1\n",
                log.display()
            ),
        )
        .expect("write");
        std::fs::set_permissions(&script, std::fs::Permissions::from_mode(0o755)).expect("chmod");
        let error = YtDlp::new(script)
            .fetch("dQw4w9WgXcQ", None, None)
            .expect_err("rate limited");
        assert_eq!(error.code, "rate_limited");
        let calls = std::fs::read_to_string(&log).expect("log");
        assert_eq!(calls.lines().count(), 1);
        drop(guard);
    }

    #[test]
    fn temp_guard_removes_its_directory() {
        let path = temp_dir("TESTID00001");
        std::fs::create_dir_all(&path).expect("create");
        std::fs::write(path.join("file.txt"), b"x").expect("write");
        drop(TempGuard(path.clone()));
        assert!(!path.exists());
    }
}
