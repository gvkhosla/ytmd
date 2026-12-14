//! Request dispatch. One JSON object in, one JSON object out — the whole
//! surface the app (and the debug CLI) can reach.

use crate::captions::{self, timestamp};
use crate::chapters::{self, public_chapters};
use crate::clock::now_iso8601;
use crate::db::{self, Library, SearchHit, SearchRequest, VideoRow};
use crate::error::{EngineError, Result};
use crate::markdown;
use crate::ytdlp::{self, InputKind, YtDlp};
use serde::Deserialize;
use serde_json::{json, Value};

const MAX_CAPTION_FILE_BYTES: u64 = 5_000_000;

#[derive(Debug, Default, Deserialize)]
pub struct Request {
    pub cmd: String,
    #[serde(default)]
    pub library: Option<String>,
    #[serde(default)]
    pub video: Option<String>,
    #[serde(default)]
    pub url: Option<String>,
    #[serde(default)]
    pub path: Option<String>,
    #[serde(default)]
    pub title: Option<String>,
    #[serde(default)]
    pub channel: Option<String>,
    #[serde(default)]
    pub lang: Option<String>,
    #[serde(default)]
    pub query: Option<Value>,
    #[serde(default, rename = "match")]
    pub matching: Option<String>,
    #[serde(default)]
    pub limit: Option<usize>,
    #[serde(default)]
    pub offset: Option<usize>,
    #[serde(default)]
    pub context: Option<f64>,
    #[serde(default)]
    pub diverse: Option<bool>,
    #[serde(default)]
    pub max_chars: Option<usize>,
    #[serde(default)]
    pub duration: Option<f64>,
    #[serde(default)]
    pub cookies_from_browser: Option<String>,
    #[serde(default)]
    pub force: Option<bool>,
    #[serde(default)]
    pub dir: Option<String>,
    #[serde(default)]
    pub yt_dlp: Option<String>,
}

impl Request {
    fn library(&self) -> Library {
        match self.library.as_deref() {
            Some(value) if !value.trim().is_empty() => Library::new(expand(value.trim())),
            _ => Library::new(Library::default_dir()),
        }
    }

    fn required(&self, value: &Option<String>, name: &str) -> Result<String> {
        value
            .as_deref()
            .map(str::trim)
            .filter(|text| !text.is_empty())
            .map(|text| text.to_string())
            .ok_or_else(|| {
                EngineError::new(
                    "usage",
                    format!("`{}` is required for `{}`.", name, self.cmd),
                )
            })
    }

    fn ytdlp(&self) -> Result<YtDlp> {
        Ok(YtDlp::new(ytdlp::find_binary(self.yt_dlp.as_deref())?))
    }
}

fn expand(value: &str) -> std::path::PathBuf {
    if let Some(rest) = value.strip_prefix("~/") {
        if let Some(home) = std::env::var_os("HOME") {
            return std::path::PathBuf::from(home).join(rest);
        }
    }
    std::path::PathBuf::from(value)
}

fn query_words(value: Option<&Value>) -> Vec<String> {
    match value {
        Some(Value::String(text)) => vec![text.clone()],
        Some(Value::Array(items)) => items
            .iter()
            .filter_map(|item| item.as_str().map(|text| text.to_string()))
            .collect(),
        _ => Vec::new(),
    }
}

fn bounded(value: Option<usize>, default: usize, minimum: usize, maximum: usize) -> usize {
    value.unwrap_or(default).clamp(minimum, maximum)
}

/// Run one command and return the response body (without the ok/error wrapper).
pub fn dispatch(request: &Request) -> Result<Value> {
    match request.cmd.as_str() {
        "doctor" => doctor(request),
        "list" => list(request),
        "info" => info(request),
        "transcript" => transcript(request),
        "search" => search(request),
        "map" => map(request),
        "expand" => expand_input(request),
        "add" => add(request),
        "import_captions" => import_captions(request),
        "remove" => remove(request),
        "markdown" => markdown_of(request),
        "export_markdown" => export_markdown(request),
        "export_all" => export_all(request),
        other => Err(EngineError::new(
            "usage",
            format!("Unknown command: {}", other),
        )),
    }
}

fn doctor(request: &Request) -> Result<Value> {
    let library = request.library();
    let stats = library.stats()?;
    let binary = ytdlp::find_binary(request.yt_dlp.as_deref());
    let (path, version, problem) = match &binary {
        Ok(path) => {
            let version = YtDlp::new(path.clone()).version();
            (Some(path.to_string_lossy().to_string()), version, None)
        }
        Err(error) => (None, None, Some(error.message.clone())),
    };
    let markdown_count = std::fs::read_dir(&library.dir)
        .map(|entries| {
            entries
                .flatten()
                .filter(|entry| entry.path().extension().map_or(false, |ext| ext == "md"))
                .count()
        })
        .unwrap_or(0);
    Ok(json!({
        "ok": binary.is_ok(),
        "engine_version": crate::VERSION,
        "library": library.dir.to_string_lossy(),
        "database": library.db_path().to_string_lossy(),
        "schema": db::SCHEMA,
        "videos": stats.videos,
        "passages": stats.passages,
        "markdown_files": markdown_count,
        "yt_dlp_path": path,
        "yt_dlp_version": version,
        "yt_dlp_error": problem,
        "notes": [
            "Captions are required; the app does not transcribe audio.",
            "Import uses yt-dlp (bundled with the app, or your own). Nothing is downloaded except one caption track."
        ]
    }))
}

fn list(request: &Request) -> Result<Value> {
    let library = request.library();
    let limit = bounded(request.limit, 50, 1, 100);
    let offset = request.offset.unwrap_or(0);
    let Some(conn) = library.open_read()? else {
        return Ok(json!({ "videos": [], "library": library.dir.to_string_lossy() }));
    };
    let query = request.query.as_ref().and_then(|value| value.as_str());
    let mut videos = db::list(&conn, query, limit, offset)?;
    for video in &mut videos {
        video.path = library
            .markdown_path(&video.id)
            .to_string_lossy()
            .to_string();
    }
    Ok(json!({ "videos": videos, "library": library.dir.to_string_lossy() }))
}

fn with_video<T>(
    request: &Request,
    work: impl FnOnce(&Library, &rusqlite::Connection, &VideoRow) -> Result<T>,
) -> Result<T> {
    let library = request.library();
    let key = request.required(&request.video, "video")?;
    let conn = library
        .open_read()?
        .ok_or_else(|| EngineError::new("not_found", "No library yet. Add a video first."))?;
    let row = db::resolve(&conn, &key)?;
    work(&library, &conn, &row)
}

fn info(request: &Request) -> Result<Value> {
    with_video(request, |library, conn, row| {
        let mut info = db::info(conn, row);
        info.path = library.markdown_path(&row.id).to_string_lossy().to_string();
        Ok(serde_json::to_value(info).unwrap_or(Value::Null))
    })
}

fn transcript(request: &Request) -> Result<Value> {
    with_video(request, |library, conn, row| {
        let cues = db::cues_of(row);
        let from = request.offset.map(|value| value as f64);
        let scoped = match from {
            Some(start) if start > 0.0 => captions::window(&cues, start, None),
            _ => cues.clone(),
        };
        let passages = db::cited_passages(row, &scoped);
        let mut info = db::info(conn, row);
        info.path = library.markdown_path(&row.id).to_string_lossy().to_string();
        Ok(json!({
            "video": info,
            "passages": passages,
            "cue_count": cues.len(),
            "passage_count": passages.len(),
        }))
    })
}

fn search(request: &Request) -> Result<Value> {
    let library = request.library();
    let words = query_words(request.query.as_ref());
    if words.is_empty() || words.iter().any(|word| word.trim().is_empty()) {
        return Err(EngineError::new(
            "invalid_query",
            "Enter at least one search word.",
        ));
    }
    let matching = request.matching.as_deref().unwrap_or("all");
    // Validate the query before touching the library, so a punctuation-only
    // query is a usage error whether or not a library exists yet.
    let _ = db::lexical_query(&words.join(" "), matching)?;
    let Some(conn) = library.open_read()? else {
        return Ok(json!({ "hits": [], "library": library.dir.to_string_lossy() }));
    };
    let scope = request
        .video
        .as_deref()
        .map(str::trim)
        .filter(|value| !value.is_empty())
        .map(|value| db::resolve(&conn, value).map(|row| row.id))
        .transpose()?;
    let channel = request
        .channel
        .as_deref()
        .map(str::trim)
        .filter(|value| !value.is_empty())
        .map(|value| value.to_string());
    let hits = db::search(
        &conn,
        &SearchRequest {
            query: &words.join(" "),
            matching,
            video: scope.as_deref(),
            channel: channel.as_deref(),
            limit: bounded(request.limit, 10, 1, 100),
            context: request.context.unwrap_or(15.0).clamp(0.0, 120.0),
            diverse: request.diverse.unwrap_or(false),
        },
    )?;
    let titles: Vec<Value> = hits.iter().map(|hit| hit_json(hit)).collect();
    Ok(json!({ "hits": titles, "query": words.join(" ") }))
}

fn hit_json(hit: &SearchHit) -> Value {
    serde_json::to_value(hit).unwrap_or(Value::Null)
}

fn map(request: &Request) -> Result<Value> {
    with_video(request, |_library, _conn, row| {
        let cues = db::cues_of(row);
        let chapters = public_chapters(
            &row.id,
            row.chapters_json.as_deref(),
            &row.description,
            row.duration_s,
        );
        let limit = bounded(request.limit, 50, 1, 200);
        let offset = request.offset.unwrap_or(0);
        let max_chars = bounded(request.max_chars, 8000, 256, 100_000);
        let (kind, total, page): (String, usize, Vec<Value>) = if chapters.is_empty() {
            let duration = row.duration_s.or_else(|| {
                cues.iter()
                    .map(|cue| cue.end)
                    .fold(None, |acc: Option<f64>, end| {
                        Some(acc.map_or(end, |value| value.max(end)))
                    })
            });
            (
                "generated_time_sections".to_string(),
                chapters::generated_section_count(duration),
                chapters::generated_time_sections_page(duration, offset, limit),
            )
        } else {
            let total = chapters.len();
            (
                "publisher_chapters".to_string(),
                total,
                chapters
                    .iter()
                    .enumerate()
                    .skip(offset.min(total))
                    .take(limit)
                    .map(|(index, chapter)| {
                        json!({ "number": index + 1, "title": chapter.title, "start": chapter.start, "end": chapter.end })
                    })
                    .collect(),
            )
        };
        let streams: Vec<String> = page
            .iter()
            .map(|section| {
                let start = section["start"].as_f64().unwrap_or(0.0);
                let end = section["end"].as_f64().filter(|end| *end > start);
                captions::passages(&captions::window(&cues, start, end))
                    .iter()
                    .map(|passage| passage.text.clone())
                    .collect::<Vec<_>>()
                    .join(" ")
            })
            .collect();
        let lengths: Vec<usize> = streams
            .iter()
            .map(|stream| stream.chars().count())
            .collect();
        let shares = chapters::fair_string_shares(&lengths, max_chars);
        let mut items = Vec::new();
        let mut used = 0usize;
        for ((section, stream), share) in page.iter().zip(streams.iter()).zip(shares.iter()) {
            let preview: String = stream.chars().take(*share).collect();
            used += preview.chars().count();
            let start = section["start"].as_f64().unwrap_or(0.0);
            let end = section["end"].as_f64().filter(|end| *end > start);
            let caption_chars: usize = captions::window(&cues, start, end)
                .iter()
                .map(|cue| cue.text.chars().count())
                .sum();
            items.push(json!({
                "number": section["number"],
                "title": section["title"],
                "start": start,
                "end": section["end"],
                "caption_chars": caption_chars,
                "preview": preview,
                "preview_truncated": preview.chars().count() < stream.chars().count(),
                "empty": stream.is_empty(),
            }));
        }
        Ok(json!({
            "video_id": row.id,
            "section_kind": kind,
            "sections": items,
            "total_sections": total,
            "offset": offset,
            "limit": limit,
            "has_more": offset + items.len() < total,
            "preview_budget": { "max_chars": max_chars, "used_chars": used },
        }))
    })
}

fn expand_input(request: &Request) -> Result<Value> {
    let url = request.required(&request.url, "url")?;
    let (kind, ident) = ytdlp::classify_input(&url)?;
    match kind {
        InputKind::Video => Ok(json!({
            "kind": "video",
            "entries": [{ "id": ident, "title": Value::Null, "url": ytdlp::url_for(&ident, None) }]
        })),
        InputKind::Collection => {
            let tool = request.ytdlp()?;
            let limit = bounded(request.limit, 10, 1, 25);
            let entries =
                tool.playlist_entries(&url, limit, request.cookies_from_browser.as_deref())?;
            if entries.is_empty() {
                return Err(EngineError::new(
                    "empty_collection",
                    "No videos found in that playlist or channel.",
                ));
            }
            Ok(json!({
                "kind": "collection",
                "entries": entries
                    .iter()
                    .map(|entry| json!({ "id": entry.id, "title": entry.title, "url": ytdlp::url_for(&entry.id, None) }))
                    .collect::<Vec<Value>>()
            }))
        }
    }
}

fn saved_payload(library: &Library, row: &VideoRow, status: &str, path: String) -> Value {
    json!({
        "status": status,
        "id": row.id,
        "title": row.title,
        "channel": row.channel,
        "url": row.url,
        "path": path,
        "captions": row.captions,
        "lang": row.lang,
        "duration_s": row.duration_s,
        "caption_format": row.caption_format,
        "chapters": public_chapters(&row.id, row.chapters_json.as_deref(), &row.description, row.duration_s)
            .iter()
            .enumerate()
            .map(|(index, chapter)| json!({
                "number": index + 1,
                "start": chapter.start,
                "title": chapter.title,
                "end": chapter.end,
                "url": chapter.url
            }))
            .collect::<Vec<Value>>(),
        "library": library.dir.to_string_lossy(),
    })
}

fn add(request: &Request) -> Result<Value> {
    let library = request.library();
    let url = request.required(&request.url, "url")?;
    let force = request.force.unwrap_or(false);
    let language = request
        .lang
        .as_deref()
        .map(str::trim)
        .filter(|value| !value.is_empty());
    let browser = request
        .cookies_from_browser
        .as_deref()
        .map(str::trim)
        .filter(|value| !value.is_empty());
    if let Some(language) = language {
        if !ytdlp::language_pattern().is_match(language) {
            return Err(EngineError::new(
                "invalid_language",
                "Use a caption language code such as `en` or `en-US`.",
            ));
        }
    }

    let (kind, ident) = ytdlp::classify_input(&url)?;
    let tool = request.ytdlp()?;
    let targets: Vec<String> = match kind {
        InputKind::Video => vec![ident],
        InputKind::Collection => {
            let limit = bounded(request.limit, 10, 1, 25);
            let entries = tool.playlist_entries(&url, limit, browser)?;
            if entries.is_empty() {
                return Err(EngineError::new(
                    "empty_collection",
                    "No videos found in that playlist or channel.",
                ));
            }
            entries.into_iter().map(|entry| entry.id).collect()
        }
    };
    let batch = targets.len() > 1;
    let mut results: Vec<Value> = Vec::new();
    let mut stopped: Option<String> = None;
    let mut failed = false;

    for target in targets {
        let entry_url = ytdlp::url_for(&target, None);
        if let Some(reason) = &stopped {
            failed = true;
            results.push(json!({
                "status": "skipped",
                "url": entry_url,
                "error": { "code": "batch_stopped", "message": format!("Not attempted after {}.", reason) }
            }));
            continue;
        }
        let outcome = (|| -> Result<Value> {
            let mut conn = library.open_write()?;
            if db::exists(&conn, &target) && !force {
                let row = db::resolve(&conn, &target)?;
                let path = library.markdown_path(&row.id).to_string_lossy().to_string();
                return Ok(saved_payload(&library, &row, "existing", path));
            }
            let row = tool.fetch(&target, language, browser)?;
            if force {
                db::save(&mut conn, &row)?;
            } else if !db::save_if_absent(&mut conn, &row)? {
                // A parallel save stored this video while we fetched; keep it.
                let row = db::resolve(&conn, &target)?;
                let path = library.markdown_path(&row.id).to_string_lossy().to_string();
                return Ok(saved_payload(&library, &row, "existing", path));
            }
            let path = markdown::write_markdown(&library.dir, &row)?
                .to_string_lossy()
                .to_string();
            Ok(saved_payload(&library, &row, "saved", path))
        })();
        match outcome {
            Ok(value) => results.push(value),
            Err(error) => {
                // A single requested video keeps the plain error envelope.
                if !batch {
                    return Err(error);
                }
                failed = true;
                if matches!(error.code.as_str(), "rate_limited" | "interrupted") {
                    stopped = Some(error.code.clone());
                }
                results.push(json!({
                    "status": "error",
                    "url": entry_url,
                    "error": error_body(&error)
                }));
            }
        }
    }
    if !batch {
        return Ok(results.into_iter().next().unwrap_or(Value::Null));
    }
    Ok(json!({ "results": results, "failed": failed }))
}

fn import_captions(request: &Request) -> Result<Value> {
    let library = request.library();
    let path = request.required(&request.path, "path")?;
    let key = ytdlp::require_video_id(&request.required(&request.video, "video")?)?;
    let resolved = expand(&path);
    let metadata = std::fs::metadata(&resolved)
        .map_err(|_| EngineError::new("not_found", format!("File not found: {}", path)))?;
    if !metadata.is_file() {
        return Err(EngineError::new(
            "not_found",
            format!("File not found: {}", path),
        ));
    }
    if metadata.len() > MAX_CAPTION_FILE_BYTES {
        return Err(EngineError::new(
            "invalid_captions",
            "Caption file is too large.",
        ));
    }
    let raw = String::from_utf8(std::fs::read(&resolved)?).map_err(|error| {
        EngineError::new(
            "invalid_captions",
            format!("Caption file is not UTF-8: {}", error),
        )
    })?;
    let suffix = resolved
        .extension()
        .and_then(|ext| ext.to_str())
        .unwrap_or("");
    let (cues, format) = captions::parse_caption_file(&raw, suffix)?;
    if cues.is_empty() {
        return Err(EngineError::new(
            "invalid_captions",
            "Caption file contained no timed text.",
        ));
    }
    let mut conn = library.open_write()?;
    let force = request.force.unwrap_or(false);
    let existing = db::exists(&conn, &key);
    if existing && !force {
        return Err(EngineError::new(
            "already_saved",
            "A saved track already exists for this ID. Replace it to continue.",
        ));
    }
    let derived = request.duration.is_none();
    let duration = request.duration.or_else(|| {
        cues.iter()
            .map(|cue| cue.end)
            .fold(None, |acc: Option<f64>, end| {
                Some(acc.map_or(end, |value| value.max(end)))
            })
    });
    let duration = duration.map(|value| value.ceil()).unwrap_or(0.0);
    let row = VideoRow {
        id: key.clone(),
        title: request
            .title
            .clone()
            .filter(|value| !value.trim().is_empty())
            .unwrap_or(key.clone()),
        channel: request.channel.clone().unwrap_or_default(),
        url: ytdlp::url_for(&key, None),
        uploaded_at: String::new(),
        duration_s: Some(duration),
        description: String::new(),
        captions: "user_supplied".to_string(),
        lang: request
            .lang
            .clone()
            .filter(|value| !value.trim().is_empty()),
        ingested_at: now_iso8601(),
        transcript: captions::transcript(&cues),
        cues_json: serde_json::to_string(&cues).unwrap_or_else(|_| "[]".to_string()),
        raw_captions: raw,
        caption_format: format.clone(),
        chapters_json: None,
    };
    db::save(&mut conn, &row)?;
    let written = markdown::write_markdown(&library.dir, &row)?
        .to_string_lossy()
        .to_string();
    let mut payload = saved_payload(
        &library,
        &row,
        if existing { "replaced" } else { "imported" },
        written,
    );
    if let Some(object) = payload.as_object_mut() {
        object.insert("duration_derived".to_string(), json!(derived));
        object.insert(
            "provenance".to_string(),
            json!("User-supplied captions; not publisher provenance."),
        );
    }
    Ok(payload)
}

fn remove(request: &Request) -> Result<Value> {
    let library = request.library();
    let key = request.required(&request.video, "video")?;
    if !request.force.unwrap_or(false) {
        return Err(EngineError::new(
            "confirmation_required",
            "Deleting a saved video requires an explicit confirmation.",
        ));
    }
    let conn = library
        .open_write()
        .map_err(|error| EngineError::new(&error.code, error.message.clone()))?;
    let id = db::remove(&conn, &library, &key)?;
    Ok(json!({ "status": "removed", "id": id }))
}

fn markdown_of(request: &Request) -> Result<Value> {
    with_video(request, |library, _conn, row| {
        Ok(json!({
            "markdown": markdown::markdown(row),
            "path": library.markdown_path(&row.id).to_string_lossy(),
        }))
    })
}

fn export_markdown(request: &Request) -> Result<Value> {
    with_video(request, |library, _conn, row| {
        let target = request
            .dir
            .as_deref()
            .map(expand)
            .unwrap_or_else(|| library.dir.clone());
        let path = markdown::write_markdown(&target, row)?;
        Ok(json!({ "path": path.to_string_lossy() }))
    })
}

fn export_all(request: &Request) -> Result<Value> {
    let library = request.library();
    let target = request
        .dir
        .as_deref()
        .map(expand)
        .unwrap_or_else(|| library.dir.clone());
    let conn = library
        .open_read()?
        .ok_or_else(|| EngineError::new("not_found", "No library yet. Add a video first."))?;
    let scoped = Library::new(target);
    let files = db::export_all(&conn, &scoped)?;
    Ok(json!({ "files": files, "count": files.len(), "directory": scoped.dir.to_string_lossy() }))
}

pub fn error_body(error: &EngineError) -> Value {
    let mut body = json!({ "code": error.code, "message": error.message });
    if !error.next.is_empty() {
        if let Some(object) = body.as_object_mut() {
            object.insert(
                "next".to_string(),
                serde_json::to_value(&error.next).unwrap_or(Value::Null),
            );
        }
    }
    body
}

/// Wrap a dispatch result in the `{ok, data}` / `{ok, error}` envelope.
pub fn respond(request: &Request) -> Value {
    match dispatch(request) {
        Ok(data) => json!({ "ok": true, "data": data }),
        Err(error) => json!({ "ok": false, "error": error_body(&error) }),
    }
}

/// Parse and run a raw request document.
pub fn run_json(raw: &str) -> Value {
    let request: Request = match serde_json::from_str(raw) {
        Ok(request) => request,
        Err(error) => {
            return json!({
                "ok": false,
                "error": { "code": "usage", "message": format!("Unreadable request: {}", error) }
            })
        }
    };
    respond(&request)
}

/// Human-readable one-liner used by the debug CLI.
pub fn describe(data: &Value) -> String {
    if let Some(videos) = data.get("videos").and_then(|value| value.as_array()) {
        if videos.is_empty() {
            return "No saved videos.".to_string();
        }
        return videos
            .iter()
            .map(|video| {
                format!(
                    "{}  {}\n  {} · {} · {}",
                    video["id"].as_str().unwrap_or(""),
                    video["title"].as_str().unwrap_or(""),
                    video["channel"].as_str().unwrap_or("Unknown channel"),
                    video["lang"].as_str().unwrap_or("?"),
                    video["duration_s"]
                        .as_f64()
                        .map(timestamp)
                        .unwrap_or_else(|| "Unknown duration".to_string())
                )
            })
            .collect::<Vec<_>>()
            .join("\n");
    }
    if let Some(hits) = data.get("hits").and_then(|value| value.as_array()) {
        if hits.is_empty() {
            return "No matches. Try fewer keywords; search is lexical, not semantic.".to_string();
        }
        return hits
            .iter()
            .map(|hit| {
                let body = hit
                    .get("context")
                    .and_then(|context| context.get("text"))
                    .and_then(|text| text.as_str())
                    .or_else(|| hit["text"].as_str())
                    .unwrap_or("");
                format!(
                    "{}  {} [{}]\n{}\n{}",
                    hit["video_id"].as_str().unwrap_or(""),
                    hit["title"].as_str().unwrap_or(""),
                    hit["start"].as_f64().map(timestamp).unwrap_or_default(),
                    body,
                    hit["url"].as_str().unwrap_or("")
                )
            })
            .collect::<Vec<_>>()
            .join("\n\n");
    }
    if let Some(passages) = data.get("passages").and_then(|value| value.as_array()) {
        return passages
            .iter()
            .map(|passage| {
                format!(
                    "[{}] {}",
                    passage["start"].as_f64().map(timestamp).unwrap_or_default(),
                    passage["text"].as_str().unwrap_or("")
                )
            })
            .collect::<Vec<_>>()
            .join("\n\n");
    }
    serde_json::to_string_pretty(data).unwrap_or_else(|_| "{}".to_string())
}

#[cfg(test)]
mod tests {
    use super::*;

    fn temp_library(name: &str) -> String {
        let dir = std::env::temp_dir().join(format!("ytmd-api-{}-{}", name, std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        dir.to_string_lossy().to_string()
    }

    #[test]
    fn unknown_commands_are_usage_errors() {
        let response = run_json(r#"{"cmd":"nope"}"#);
        assert_eq!(response["ok"], false);
        assert_eq!(response["error"]["code"], "usage");
    }

    #[test]
    fn unreadable_requests_do_not_panic() {
        let response = run_json("not json");
        assert_eq!(response["ok"], false);
        assert_eq!(response["error"]["code"], "usage");
    }

    #[test]
    fn empty_library_lists_cleanly() {
        let library = temp_library("empty");
        let response = run_json(&format!(r#"{{"cmd":"list","library":"{}"}}"#, library));
        assert_eq!(response["ok"], true);
        assert_eq!(
            response["data"]["videos"]
                .as_array()
                .map(|items| items.len()),
            Some(0)
        );
    }

    #[test]
    fn search_requires_words() {
        let library = temp_library("nowords");
        let response = run_json(&format!(
            r#"{{"cmd":"search","library":"{}","query":"..."}}"#,
            library
        ));
        assert_eq!(response["ok"], false);
        assert_eq!(response["error"]["code"], "invalid_query");
    }

    #[test]
    fn delete_requires_confirmation() {
        let library = temp_library("confirm");
        let response = run_json(&format!(
            r#"{{"cmd":"remove","library":"{}","video":"DHjqpvDnNGE"}}"#,
            library
        ));
        assert_eq!(response["ok"], false);
        assert_eq!(response["error"]["code"], "confirmation_required");
    }

    #[test]
    fn importing_a_caption_file_round_trips() {
        let library = temp_library("import");
        let source = std::env::temp_dir().join(format!("ytmd-captions-{}.vtt", std::process::id()));
        std::fs::write(
            &source,
            "WEBVTT\n\n00:00:01.000 --> 00:00:03.000\nHello from a file\n",
        )
        .expect("write");
        let response = run_json(&format!(
            r#"{{"cmd":"import_captions","library":"{}","path":"{}","video":"DHjqpvDnNGE","title":"Imported"}}"#,
            library,
            source.to_string_lossy()
        ));
        assert_eq!(response["ok"], true, "{}", response);
        assert_eq!(response["data"]["status"], "imported");
        assert_eq!(response["data"]["caption_format"], "vtt");
        assert!(std::path::Path::new(response["data"]["path"].as_str().unwrap_or("")).exists());

        let transcript = run_json(&format!(
            r#"{{"cmd":"transcript","library":"{}","video":"DHjqpvDnNGE"}}"#,
            library
        ));
        assert_eq!(
            transcript["data"]["passages"]
                .as_array()
                .map(|items| items.len()),
            Some(1)
        );
        assert_eq!(transcript["data"]["video"]["captions"], "user_supplied");

        let duplicate = run_json(&format!(
            r#"{{"cmd":"import_captions","library":"{}","path":"{}","video":"DHjqpvDnNGE"}}"#,
            library,
            source.to_string_lossy()
        ));
        assert_eq!(duplicate["error"]["code"], "already_saved");
        let _ = std::fs::remove_dir_all(&library);
        let _ = std::fs::remove_file(&source);
    }

    #[test]
    fn info_and_transcript_agree_on_chapters() {
        let library = temp_library("info");
        let source = std::env::temp_dir().join(format!("ytmd-chapters-{}.srt", std::process::id()));
        std::fs::write(&source, "1\n00:00:01,000 --> 00:00:03,000\nOpening words\n")
            .expect("write");
        run_json(&format!(
            r#"{{"cmd":"import_captions","library":"{}","path":"{}","video":"DHjqpvDnNGE","title":"Chapterless"}}"#,
            library,
            source.to_string_lossy()
        ));
        let info = run_json(&format!(
            r#"{{"cmd":"info","library":"{}","video":"DHjqpvDnNGE"}}"#,
            library
        ));
        assert_eq!(
            info["data"]["chapters"].as_array().map(|items| items.len()),
            Some(0)
        );
        let map = run_json(&format!(
            r#"{{"cmd":"map","library":"{}","video":"DHjqpvDnNGE"}}"#,
            library
        ));
        assert_eq!(map["data"]["section_kind"], "generated_time_sections");
        assert_eq!(map["data"]["total_sections"], 1);
        let _ = std::fs::remove_dir_all(&library);
        let _ = std::fs::remove_file(&source);
    }

    #[test]
    fn missing_video_is_not_found() {
        let library = temp_library("missing");
        let response = run_json(&format!(
            r#"{{"cmd":"info","library":"{}","video":"DHjqpvDnNGE"}}"#,
            library
        ));
        assert_eq!(response["error"]["code"], "not_found");
    }
}
