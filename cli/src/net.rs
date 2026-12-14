//! Commands that reach the network: add and get (captions through yt-dlp),
//! discover (the HackerTube catalog) and digest (records what a digest showed).

use crate::basic::{check_range, now_iso, print_transcript};
use crate::num::Num;
use crate::store::{self, err, text, Cue, Error, Res, Row};
use crate::{output, Args};
use serde_json::{json, Map, Value};
use std::path::PathBuf;
use std::process::Command;
use ytmd_core::pyjson;

const AUTH: &str = "YouTube requires authentication. If you consent to browser-cookie access, use --cookies-from-browser BROWSER.";
const UNAVAILABLE: &str =
    "This YouTube video is unavailable. It may have been deleted, or the ID is wrong.";

fn core_error(error: ytmd_core::error::EngineError) -> Error {
    let next = error
        .next
        .iter()
        .filter_map(|step| serde_json::to_value(step).ok())
        .collect();
    Error::new(&error.code, error.message).with_next(next)
}

pub fn video_id(value: &str) -> Res<String> {
    ytmd_core::youtube::require_video_id(value).map_err(core_error)
}

// ---- yt-dlp ---------------------------------------------------------------

/// `shutil.which`: the first executable on PATH.
pub fn which(name: &str) -> Option<PathBuf> {
    use std::os::unix::fs::PermissionsExt;
    let path = std::env::var_os("PATH").unwrap_or_else(|| "/bin:/usr/bin".into());
    std::env::split_paths(&path)
        .map(|dir| dir.join(name))
        .find(|candidate| {
            std::fs::metadata(candidate)
                .is_ok_and(|meta| meta.is_file() && meta.permissions().mode() & 0o111 != 0)
        })
}

fn ytdlp_error(detail: &str) -> Error {
    let lower = detail.to_lowercase();
    if detail.contains("429") || lower.contains("too many requests") {
        return Error::new("rate_limited", "YouTube rate-limited this request. Wait before retrying; cookies are not a guaranteed fix.");
    }
    if [
        "sign in",
        "login",
        "cookies",
        "private video",
        "confirm your age",
    ]
    .iter()
    .any(|s| lower.contains(s))
    {
        return Error::new("authentication_required", AUTH);
    }
    if [
        "this video is unavailable",
        "video unavailable",
        "has been removed",
        "has been deleted",
        "video does not exist",
    ]
    .iter()
    .any(|s| lower.contains(s))
    {
        return Error::new("video_unavailable", UNAVAILABLE);
    }
    let chars: Vec<char> = detail.chars().collect();
    let tail: String = chars[chars.len().saturating_sub(1500)..].iter().collect();
    Error::new(
        "download_failed",
        if tail.is_empty() {
            "yt-dlp failed.".to_string()
        } else {
            tail
        },
    )
}

fn run_ytdlp(args: &[String], allow_playlist: bool) -> Res<String> {
    let Some(binary) = which("yt-dlp") else {
        return err(
            "missing_dependency",
            "Install yt-dlp: brew install yt-dlp (macOS) or pipx install yt-dlp (Linux).",
        );
    };
    let mut command = Command::new(binary);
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
        .args(args);
    let (status, out, errors) =
        ytmd_core::ytdlp::run_bounded(&mut command, 180).map_err(|error| {
            if error.code == "timeout" {
                Error::new("timeout", "YouTube request timed out. Try again later.")
            } else {
                Error::new("operation_failed", error.message)
            }
        })?;
    if !status.success() {
        let detail = if errors.trim().is_empty() {
            out.trim()
        } else {
            errors.trim()
        };
        return Err(ytdlp_error(detail));
    }
    Ok(out)
}

fn cookies(browser: Option<&str>) -> Vec<String> {
    browser.map_or_else(Vec::new, |browser| {
        vec!["--cookies-from-browser".into(), browser.into()]
    })
}

fn s(value: Option<&Value>) -> &str {
    value.and_then(Value::as_str).unwrap_or("")
}

fn require_available(info: &Value, key: &str) -> Res<()> {
    let availability = s(info.get("availability")).to_lowercase();
    let title = s(info.get("title")).trim().to_string();
    if matches!(
        availability.as_str(),
        "private" | "premium_only" | "subscriber_only" | "needs_auth"
    ) || title.to_lowercase() == "[private video]"
    {
        return err("authentication_required", AUTH);
    }
    let stub = title == format!("youtube video #{}", key)
        || matches!(
            title.to_lowercase().as_str(),
            "[deleted video]" | "[unavailable video]"
        );
    let missing = info.get("duration").is_none_or(Value::is_null)
        && !(store::truthy(info.get("channel")) || store::truthy(info.get("uploader")));
    let has_content = ["formats", "subtitles", "automatic_captions", "live_status"]
        .iter()
        .any(|field| store::truthy(info.get(*field)));
    if availability == "unavailable" || (stub && missing && !has_content) {
        return err("video_unavailable", UNAVAILABLE);
    }
    Ok(())
}

/// The CLI's `chapters_from_player`: player chapters, else description lines.
fn chapters_from_player(info: &Value, description: &str, duration: Option<Num>) -> Vec<Value> {
    let mut items: Vec<(f64, String, Option<f64>)> = Vec::new();
    let as_float = |value: Option<&Value>| -> Option<f64> {
        match value? {
            Value::Bool(flag) => Some(*flag as i64 as f64),
            Value::String(text) => crate::args::py_float(text),
            other => Num::from_value(other).map(Num::f),
        }
    };
    if let Some(Value::Array(raw)) = info.get("chapters") {
        for chapter in raw {
            let Value::Object(chapter) = chapter else {
                items.clear();
                break;
            };
            let title_value = chapter.get("title").filter(|t| store::truthy(Some(t)));
            let title = ytmd_core::captions::normalize(
                &title_value.map_or(String::new(), |t| store::py_str(Some(t))),
            );
            let Some(start) = as_float(chapter.get("start_time")) else {
                items.clear();
                break;
            };
            let end_value = chapter.get("end_time").filter(|v| !v.is_null());
            let mut end = match end_value {
                None => None,
                Some(value) => match as_float(Some(value)) {
                    Some(end) => Some(end),
                    None => {
                        items.clear();
                        break;
                    }
                },
            };
            if title.is_empty() || !start.is_finite() || start < 0.0 {
                continue;
            }
            if end.is_some_and(|end| !end.is_finite() || end < start) {
                end = None;
            }
            items.push((start, title, end));
        }
    }
    let result = if items.is_empty() {
        Vec::new()
    } else {
        store::finish_chapters(items, duration)
    };
    if result.is_empty() {
        store::parse_chapters(description, duration)
    } else {
        result
    }
}

fn temp_dir() -> PathBuf {
    let nanos = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map_or(0, |d| d.as_nanos());
    std::env::temp_dir().join(format!("ytmd-{}-{}", std::process::id(), nanos))
}

fn captions_next(key: &str) -> Vec<Value> {
    let (video, target) = if store::is_id(key) {
        (key.to_string(), store::url_for(key, None))
    } else {
        ("VIDEO_ID".into(), "URL".into())
    };
    vec![
        json!({"action": "import", "command": format!("ytmd import FILE --video {} --title \"Title\" --json", video), "ask": "If you already have VTT, JSON3, or SRT captions, import them. User-supplied captions are not publisher provenance."}),
        json!({"action": "cookies", "command": format!("ytmd add {} --cookies-from-browser BROWSER --json", target), "ask": "Ask the user before reading browser cookies. Cookies are not a guaranteed fix and are not a transcription fallback."}),
    ]
}

fn fetch(key: &str, language: Option<&str>, browser: Option<&str>) -> Res<Row> {
    let url = store::url_for(key, None);
    let mut meta_args = vec!["--dump-single-json".to_string()];
    meta_args.extend(cookies(browser));
    meta_args.extend(["--".into(), url.clone()]);
    let info: Value = serde_json::from_str(&run_ytdlp(&meta_args, false)?)
        .map_err(|e| Error::new("operation_failed", e.to_string()))?;
    if s(info.get("id")) != key || s(info.get("_type")) == "playlist" {
        return err("invalid_video", "YouTube returned an unexpected video.");
    }
    require_available(&info, key)?;
    let (lang, source) = ytmd_core::ytdlp::choose_track(&info, language).map_err(core_error)?;
    let dir = temp_dir();
    std::fs::create_dir_all(&dir)?;
    let result = (|| -> Res<(String, String, Vec<Cue>)> {
        let mut args = vec![
            if source == "manual" {
                "--write-subs"
            } else {
                "--write-auto-subs"
            }
            .to_string(),
            "--sub-langs".into(),
            lang.replace('-', "\\-"),
            "--sub-format".into(),
            "json3/vtt".into(),
            "--no-simulate".into(),
            "-o".into(),
            store::path_str(&dir.join("captions.%(ext)s")),
        ];
        args.extend(cookies(browser));
        args.extend(["--".into(), url.clone()]);
        run_ytdlp(&args, false)?;
        let mut files: Vec<PathBuf> = std::fs::read_dir(&dir)?
            .flatten()
            .map(|entry| entry.path())
            .filter(|path| {
                matches!(
                    path.extension().and_then(|e| e.to_str()),
                    Some("json3" | "vtt")
                )
            })
            .collect();
        files.sort();
        if files.len() != 1 {
            return Err(Error::new("captions_unavailable", "Expected one caption file; none or multiple were returned. Update yt-dlp and retry.").with_next(captions_next(key)));
        }
        let bytes = std::fs::read(&files[0])?;
        let raw =
            String::from_utf8(bytes).map_err(|e| Error::new("operation_failed", e.to_string()))?;
        let raw = raw.strip_prefix('\u{feff}').unwrap_or(&raw).to_string();
        let format = files[0]
            .extension()
            .and_then(|e| e.to_str())
            .unwrap_or("vtt")
            .to_string();
        let cues = if format == "json3" {
            ytmd_core::captions::parse_json3(&raw)
        } else {
            ytmd_core::captions::parse_vtt(&raw)
        }
        .map_err(core_error)?;
        let cues = cues
            .into_iter()
            .map(|c| Cue {
                start: Num::Float(c.start),
                end: Num::Float(c.end),
                text: c.text,
            })
            .collect();
        Ok((raw, format, cues))
    })();
    let _ = std::fs::remove_dir_all(&dir);
    let (raw, format, cues) = result?;
    if cues.is_empty() {
        return err("invalid_captions", "YouTube returned empty captions.");
    }
    let mut uploaded = s(info.get("upload_date")).to_string();
    if uploaded.len() == 8 && uploaded.bytes().all(|b| b.is_ascii_digit()) {
        uploaded = format!("{}-{}-{}", &uploaded[..4], &uploaded[4..6], &uploaded[6..]);
    }
    let description = s(info.get("description")).to_string();
    let duration_value = info.get("duration").cloned().unwrap_or(Value::Null);
    let chapters = chapters_from_player(&info, &description, Num::from_value(&duration_value));
    let pick_text = |keys: &[&str], fallback: &str| {
        keys.iter()
            .map(|k| info.get(*k))
            .find(|v| store::truthy(*v))
            .map_or(fallback.to_string(), |v| store::py_str(v))
    };
    let mut row = Row::new();
    for (k, v) in [
        ("id", Value::from(key)),
        ("title", pick_text(&["title"], key).into()),
        ("channel", pick_text(&["channel", "uploader"], "").into()),
        ("url", url.clone().into()),
        ("uploaded_at", uploaded.into()),
        ("duration_s", duration_value),
        ("description", description.into()),
        ("captions", source.into()),
        ("lang", lang.into()),
        ("ingested_at", now_iso().into()),
        ("transcript", store::transcript(&cues).into()),
        ("cues_json", store::cues_json(&cues).into()),
        ("raw_captions", raw.into()),
        ("caption_format", format.into()),
        (
            "chapters_json",
            if chapters.is_empty() {
                Value::Null
            } else {
                pyjson::compact(&Value::Array(chapters)).into()
            },
        ),
    ] {
        row.insert(k.into(), v);
    }
    Ok(row)
}

fn playlist_entries(url: &str, limit: i64, browser: Option<&str>) -> Res<Vec<String>> {
    let mut args = vec![
        "--flat-playlist".to_string(),
        "--playlist-end".into(),
        limit.to_string(),
        "--dump-single-json".into(),
    ];
    args.extend(cookies(browser));
    args.extend(["--".into(), url.into()]);
    let unreadable = || {
        Error::new(
            "invalid_collection",
            "YouTube returned unreadable playlist or channel metadata.",
        )
    };
    let info: Value = serde_json::from_str(&run_ytdlp(&args, true)?).map_err(|_| unreadable())?;
    if !info.is_object() {
        return Err(unreadable());
    }
    if !matches!(s(info.get("_type")), "playlist" | "multi_video") {
        let key = s(info.get("id"));
        if store::is_id(key) {
            return Ok(vec![key.to_string()]);
        }
        return err(
            "invalid_collection",
            "Pass a playlist or channel URL, or a single video.",
        );
    }
    let mut found: Vec<String> = Vec::new();
    for entry in info
        .get("entries")
        .and_then(Value::as_array)
        .map(Vec::as_slice)
        .unwrap_or_default()
    {
        if !entry.is_object() {
            continue;
        }
        let key = s(entry.get("id"));
        if store::is_id(key) && !found.iter().any(|f| f == key) {
            found.push(key.to_string());
        }
        if found.len() as i64 >= limit {
            break;
        }
    }
    Ok(found)
}

// ---- add / get ------------------------------------------------------------

struct Save<'a> {
    url: &'a str,
    lang: Option<String>,
    force: bool,
    json: bool,
    browser: Option<String>,
}

fn ensure_saved(save: &Save) -> Res<(Row, Value)> {
    let key = video_id(save.url)?;
    let mut conn = store::connect()?;
    let existing = store::fetch_row(&conn, &key)?;
    let (row, status) = match existing {
        Some(existing) if !save.force => {
            if let Some(lang) = &save.lang {
                let saved = existing.get("lang");
                if saved != Some(&Value::from(lang.as_str()))
                    && saved != Some(&Value::from(format!("{}-orig", lang)))
                {
                    return err(
                        "language_mismatch",
                        format!("Saved track is {}, not {}. Use --force to replace it, or omit --lang to read the saved track.", store::py_str(saved), lang),
                    );
                }
            }
            (existing, "existing")
        }
        _ => {
            drop(conn);
            if !save.json {
                eprintln!("Fetching {} …", store::url_for(&key, None));
            }
            let row = fetch(&key, save.lang.as_deref(), save.browser.as_deref())?;
            conn = store::connect()?;
            store::save(&mut conn, &row)?;
            (row, "saved")
        }
    };
    let path = store::write_markdown(&row, None).map_err(|error| {
        Error::new("export_failed", format!("Transcript is saved in SQLite, but markdown export failed: {}. Repair with: ytmd export", error.message))
    })?;
    let mut data = Map::new();
    data.insert("status".into(), status.into());
    data.insert("id".into(), key.into());
    for field in ["title", "url"] {
        data.insert(field.into(), row.get(field).cloned().unwrap_or(Value::Null));
    }
    data.insert("path".into(), path.into());
    for field in ["captions", "lang", "duration_s"] {
        data.insert(field.into(), row.get(field).cloned().unwrap_or(Value::Null));
    }
    data.insert(
        "chapters".into(),
        Value::Array(store::public_chapters(&row)),
    );
    Ok((row, Value::Object(data)))
}

pub fn get(args: &Args) -> Res<i32> {
    check_range(args)?;
    let url = args.str("url").unwrap_or_default();
    let (row, data) = ensure_saved(&Save {
        url: &url,
        lang: args.str("lang"),
        force: args.flag("force"),
        json: args.json(),
        browser: args.str("cookies_from_browser"),
    })?;
    print_transcript(&row, args, Some(("status", data["status"].clone())))?;
    Ok(0)
}

enum Target {
    /// A video to save, by the URL it was given as.
    Video(String),
    Failed(String, Error),
}

fn report_failure(status: &str, url: &str, error: &Error, with_next: bool) {
    eprintln!(
        "ytmd: {}: {}: {}: {}",
        status, url, error.code, error.message
    );
    if with_next {
        if let Some(ask) = error
            .next
            .first()
            .and_then(|step| step.get("ask"))
            .and_then(Value::as_str)
        {
            eprintln!("ytmd: next: {}", ask);
        }
    }
}

pub fn add(args: &Args) -> Res<i32> {
    let urls = args.strs("urls");
    let (limit, browser) = (args.int("limit", 10), args.str("cookies_from_browser"));
    let mut targets: Vec<Target> = Vec::new();
    for url in &urls {
        let resolved = (|| -> Res<Vec<Target>> {
            match ytmd_core::youtube::classify_input(url).map_err(core_error)? {
                (ytmd_core::youtube::InputKind::Video, _) => Ok(vec![Target::Video(url.clone())]),
                _ => {
                    let items = playlist_entries(url, limit, browser.as_deref())?;
                    if items.is_empty() {
                        return err(
                            "empty_collection",
                            "No videos found in that playlist or channel.",
                        );
                    }
                    Ok(items
                        .into_iter()
                        .map(|key| Target::Video(store::url_for(&key, None)))
                        .collect())
                }
            }
        })();
        match resolved {
            Ok(found) => targets.extend(found),
            Err(error) => targets.push(Target::Failed(url.clone(), error)),
        }
    }
    if urls.len() == 1 && targets.len() == 1 {
        if let Target::Failed(_, _) = &targets[0] {
            let Target::Failed(_, error) = targets.remove(0) else {
                unreachable!()
            };
            return Err(error);
        }
    }
    let batch = targets.len() > 1;
    let json = args.json();
    let mut results: Vec<Value> = Vec::new();
    let mut stopped: Option<String> = None;
    let mut failed = false;
    for target in targets {
        let (url, error, status) = match target {
            Target::Failed(url, error) => {
                failed = true;
                results.push(json!({"status": "error", "url": url, "error": error.payload()}));
                if !json {
                    report_failure("error", &url, &error, false);
                }
                continue;
            }
            Target::Video(url) => {
                if let Some(reason) = &stopped {
                    (
                        url,
                        Error::new("batch_stopped", format!("Not attempted after {}.", reason)),
                        "skipped",
                    )
                } else {
                    let save = Save {
                        url: &url,
                        lang: args.str("lang"),
                        force: args.flag("force"),
                        json,
                        browser: browser.clone(),
                    };
                    match ensure_saved(&save) {
                        Ok((row, data)) => {
                            if !json {
                                let id = text(&row, "id");
                                let hint = if store::truthy(data.get("chapters")) {
                                    format!("Outline: ytmd info {}", id)
                                } else {
                                    format!("Read: ytmd show {} --from 0:00 --to 1:00", id)
                                };
                                println!(
                                    "{}: {}\n{}\n{}",
                                    store::py_str(data.get("status")),
                                    store::py_str(row.get("title")),
                                    store::py_str(data.get("path")),
                                    hint
                                );
                            }
                            results.push(data);
                            continue;
                        }
                        Err(error) => {
                            if !batch {
                                return Err(error);
                            }
                            if matches!(error.code.as_str(), "rate_limited" | "interrupted") {
                                stopped = Some(error.code.clone());
                            }
                            (url, error, "error")
                        }
                    }
                }
            }
        };
        failed = true;
        results.push(json!({"status": status, "url": url, "error": error.payload()}));
        if !json {
            report_failure(status, &url, &error, true);
        }
    }
    if json {
        let shown = if batch {
            Value::Array(results)
        } else {
            results.into_iter().next().unwrap_or(Value::Null)
        };
        println!("{}", pyjson::pretty(&shown));
    }
    Ok(if failed { 1 } else { 0 })
}

// ---- discover / digest ----------------------------------------------------

const HACKERTUBE_URL: &str = "https://hackertube.org/download/videos.jsonl";
const MAX_CATALOG_BYTES: usize = 32_000_000;
const MAX_DIGEST_BYTES: usize = 5_000_000;

fn discovery_tables(conn: &rusqlite::Connection) -> Res<()> {
    conn.execute_batch(
        "CREATE TABLE IF NOT EXISTS discovery_catalog (
            source TEXT PRIMARY KEY, fetched_at TEXT NOT NULL, records TEXT NOT NULL);
        CREATE TABLE IF NOT EXISTS digests (
            path TEXT PRIMARY KEY, sha256 TEXT NOT NULL, recorded_at TEXT NOT NULL);
        CREATE TABLE IF NOT EXISTS digest_videos (
            path TEXT NOT NULL REFERENCES digests(path), video_id TEXT NOT NULL,
            PRIMARY KEY(path, video_id));",
    )?;
    Ok(())
}

fn fetch_hackertube() -> Res<Vec<Value>> {
    let unavailable = |detail: String| {
        Error::new(
            "discovery_unavailable",
            format!(
                "Could not fetch HackerTube: {}. Retry later; cached data is preserved.",
                detail
            ),
        )
    };
    let agent = ureq::Agent::config_builder()
        .timeout_global(Some(std::time::Duration::from_secs(30)))
        .build()
        .new_agent();
    let mut response = agent
        .get(HACKERTUBE_URL)
        .header("User-Agent", &format!("ytmd/{}", crate::VERSION))
        .call()
        .map_err(|e| unavailable(e.to_string()))?;
    let raw = response
        .body_mut()
        .with_config()
        .limit(MAX_CATALOG_BYTES as u64 + 1)
        .read_to_vec()
        .map_err(|e| unavailable(e.to_string()))?;
    parse_hackertube(&raw)
}

fn parse_hackertube(raw: &[u8]) -> Res<Vec<Value>> {
    if raw.len() > MAX_CATALOG_BYTES {
        return err(
            "invalid_catalog",
            "HackerTube export exceeds the 32 MB limit.",
        );
    }
    let invalid = |detail: &str| {
        Error::new(
            "invalid_catalog",
            format!("Invalid HackerTube export: {}", detail),
        )
    };
    let textual = std::str::from_utf8(raw).map_err(|e| invalid(&e.to_string()))?;
    let mut records = Vec::new();
    let mut ids: Vec<String> = Vec::new();
    for line in textual.lines() {
        if line.trim().is_empty() {
            continue;
        }
        let item: Value = serde_json::from_str(line).map_err(|e| invalid(&e.to_string()))?;
        let field = |name: &str| {
            item.get(name)
                .ok_or_else(|| invalid(&format!("'{}'", name)))
        };
        let (key, score, hn) = (field("vid")?, field("score")?, field("hn")?);
        let key = key
            .as_str()
            .filter(|k| store::is_id(k) && !ids.iter().any(|id| id == k))
            .ok_or_else(|| invalid("invalid or duplicate video ID"))?;
        let score = Num::from_value(score)
            .filter(|s| s.is_finite() && s.f() >= 0.0)
            .ok_or_else(|| invalid("invalid score"))?;
        let recs = hn
            .get("recommenders")
            .ok_or_else(|| invalid("'recommenders'"))?;
        let recs = recs
            .as_i64()
            .filter(|r| *r >= 0 && !recs.is_f64())
            .ok_or_else(|| invalid("invalid recommender count"))?;
        for name in [
            "title",
            "channel",
            "summary",
            "why_hn",
            "primary_topic",
            "shelf_life",
        ] {
            if !item.get(name).is_some_and(Value::is_string) {
                return Err(invalid(&format!("invalid {}", name)));
            }
        }
        ids.push(key.to_string());
        records.push(json!({
            "id": key, "url": store::url_for(key, None), "title": item["title"], "channel": item["channel"],
            "overview": item["summary"], "why_hn": item["why_hn"], "topic": item["primary_topic"],
            "shelf_life": item["shelf_life"], "score": score.value(), "recommenders": recs,
            "hackertube_url": format!("https://hackertube.org/watch/{}", key),
        }));
    }
    if records.is_empty() {
        return Err(invalid("empty export"));
    }
    Ok(records)
}

fn casefold(text: &str) -> String {
    text.to_lowercase().replace('ß', "ss")
}

pub fn discover(args: &Args) -> Res<i32> {
    let conn = store::connect()?;
    discovery_tables(&conn)?;
    let cached: Option<(String, String)> = rusqlite::OptionalExtension::optional(conn.query_row(
        "SELECT fetched_at, records FROM discovery_catalog WHERE source='hackertube'",
        [],
        |row| Ok((row.get(0)?, row.get(1)?)),
    ))?;
    let (mut records, fetched_at) = match cached {
        Some((fetched_at, raw)) if !args.flag("refresh") => {
            let records: Vec<Value> = serde_json::from_str(&raw)
                .map_err(|e| Error::new("operation_failed", e.to_string()))?;
            (records, fetched_at)
        }
        _ => {
            let records = fetch_hackertube()?;
            let fetched_at = now_iso();
            conn.execute(
                "INSERT OR REPLACE INTO discovery_catalog VALUES (?, ?, ?)",
                rusqlite::params![
                    "hackertube",
                    fetched_at,
                    pyjson::dumps(&Value::Array(records.clone()), pyjson::DEFAULT)
                ],
            )?;
            (records, fetched_at)
        }
    };
    let delivered: Vec<String> = conn
        .prepare("SELECT DISTINCT video_id FROM digest_videos")?
        .query_map([], |row| row.get(0))?
        .collect::<Result<_, _>>()?;
    let (unseen, topic) = (
        args.flag("unseen"),
        args.str("topic").filter(|t| !t.is_empty()),
    );
    records.retain(|r| {
        Num::from_value(&r["recommenders"]).is_some_and(|n| n.f() > 0.0)
            && r["shelf_life"] != "news"
            && (!unseen
                || !delivered
                    .iter()
                    .any(|id| Some(id.as_str()) == r["id"].as_str()))
            && topic
                .as_ref()
                .is_none_or(|topic| casefold(s(r.get("topic"))).contains(&casefold(topic)))
    });
    records.sort_by(|a, b| {
        let (sa, sb) = (
            Num::from_value(&a["score"]).map_or(0.0, Num::f),
            Num::from_value(&b["score"]).map_or(0.0, Num::f),
        );
        sb.partial_cmp(&sa)
            .unwrap_or(std::cmp::Ordering::Equal)
            .then_with(|| s(a.get("id")).cmp(s(b.get("id"))))
    });
    let eligible = records.len();
    let picks: Vec<Value> = records
        .into_iter()
        .take(args.int("limit", 10) as usize)
        .collect();
    let lines: Vec<String> = picks
        .iter()
        .map(|r| {
            format!(
                "{} — {}\n  {}",
                store::py_str(r.get("title")),
                s(r.get("url")),
                store::py_str(r.get("overview"))
            )
        })
        .collect();
    let mut shown = lines.join("\n\n");
    if shown.is_empty() {
        shown = "No matching videos.".into();
    }
    shown.push_str(&format!(
        "\n\nCatalog: {}. Source: HackerTube + open-index/hacker-news (ODC-By 1.0).",
        fetched_at
    ));
    let data = json!({
        "source": "hackertube", "fetched_at": fetched_at,
        "ranking": "HackerTube score descending; ties by video ID",
        "overview_basis": "HackerTube AI-generated metadata, not a transcript summary",
        "attribution": {"source": "https://hackertube.org", "archive": "https://huggingface.co/datasets/open-index/hacker-news", "license": "https://opendatacommons.org/licenses/by/1-0/"},
        "eligible": eligible, "videos": picks,
    });
    output(&data, args, &shown);
    Ok(0)
}

pub fn digest(args: &Args) -> Res<i32> {
    let path = store::resolve_path(&store::expand_user(&args.str("file").unwrap_or_default()));
    let is_md = path
        .extension()
        .is_some_and(|ext| ext.to_string_lossy().to_lowercase() == "md");
    if !is_md || !path.is_file() {
        return err(
            "invalid_digest",
            "Supply an existing Markdown (.md) digest file.",
        );
    }
    let raw = {
        use std::io::Read;
        let mut bytes = Vec::new();
        std::fs::File::open(&path)?
            .take(MAX_DIGEST_BYTES as u64 + 1)
            .read_to_end(&mut bytes)?;
        bytes
    };
    if raw.iter().all(|b| b" \t\n\r\x0b\x0c".contains(b)) || raw.len() > MAX_DIGEST_BYTES {
        return err(
            "invalid_digest",
            "Digest must be nonempty and at most 5 MB.",
        );
    }
    if std::str::from_utf8(&raw).is_err() {
        return err("invalid_digest", "Digest must be UTF-8 Markdown.");
    }
    let mut keys: Vec<String> = Vec::new();
    for value in args.strs("videos") {
        let key = video_id(&value)?;
        if !keys.contains(&key) {
            keys.push(key);
        }
    }
    keys.sort();
    let hash = crate::evidence::sha256_hex(&raw);
    let path_text = store::path_str(&path);
    let mut conn = store::connect()?;
    discovery_tables(&conn)?;
    let transaction = conn.transaction_with_behavior(rusqlite::TransactionBehavior::Immediate)?;
    let existing: Option<String> = rusqlite::OptionalExtension::optional(transaction.query_row(
        "SELECT sha256 FROM digests WHERE path=?",
        [&path_text],
        |r| r.get(0),
    ))?;
    let mut old: Vec<String> = transaction
        .prepare("SELECT video_id FROM digest_videos WHERE path=?")?
        .query_map([&path_text], |r| r.get(0))?
        .collect::<Result<_, _>>()?;
    old.sort();
    let status = match existing {
        Some(sha) => {
            if sha != hash || old != keys {
                return err(
                    "digest_conflict",
                    "This path already records a different digest. Use a new filename.",
                );
            }
            "existing"
        }
        None => {
            transaction.execute(
                "INSERT INTO digests VALUES (?, ?, ?)",
                rusqlite::params![path_text, hash, now_iso()],
            )?;
            for key in &keys {
                transaction.execute(
                    "INSERT INTO digest_videos VALUES (?, ?)",
                    rusqlite::params![path_text, key],
                )?;
            }
            "recorded"
        }
    };
    transaction.commit()?;
    let data = json!({"status": status, "file": path_text, "sha256": hash, "videos": keys});
    output(
        &data,
        args,
        &format!("Digest {}: {} ({} videos).", status, path_text, keys.len()),
    );
    Ok(0)
}
