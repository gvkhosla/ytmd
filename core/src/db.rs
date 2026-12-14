//! The local library: a schema-compatible reader and writer for the CLI's
//! SQLite database. SQLite is canonical; the app never rewrites the schema
//! unless it is creating a brand-new library.

use crate::captions::{self, Cue};
use crate::chapters::{public_chapters, PublicChapter};
use crate::error::{EngineError, Result};
use crate::ytdlp::{url_for, video_id_pattern};
use rusqlite::{Connection, OpenFlags, OptionalExtension};
use serde::{Deserialize, Serialize};
use std::collections::BTreeMap;
use std::path::PathBuf;
use std::time::Duration;

/// Schema version this engine understands. Mirrors the CLI's `SCHEMA`.
pub const SCHEMA: i64 = 2;

const VIDEO_SCHEMA: &str = "CREATE TABLE IF NOT EXISTS videos (
    id TEXT PRIMARY KEY, title TEXT NOT NULL, channel TEXT, url TEXT NOT NULL,
    uploaded_at TEXT, duration_s INTEGER, description TEXT, captions TEXT NOT NULL,
    lang TEXT, ingested_at TEXT NOT NULL, transcript TEXT NOT NULL,
    cues_json TEXT, raw_captions TEXT, caption_format TEXT, chapters_json TEXT);";

#[derive(Clone, Debug, Serialize, Deserialize, PartialEq)]
pub struct VideoRow {
    pub id: String,
    pub title: String,
    pub channel: String,
    pub url: String,
    pub uploaded_at: String,
    pub duration_s: Option<f64>,
    pub description: String,
    pub captions: String,
    pub lang: Option<String>,
    pub ingested_at: String,
    pub transcript: String,
    pub cues_json: String,
    pub raw_captions: String,
    pub caption_format: String,
    pub chapters_json: Option<String>,
}

#[derive(Clone, Debug, Serialize)]
pub struct VideoSummary {
    pub id: String,
    pub title: String,
    pub channel: String,
    pub url: String,
    pub lang: Option<String>,
    pub captions: String,
    pub duration_s: Option<f64>,
    pub uploaded_at: String,
    pub ingested_at: String,
    pub caption_format: String,
    pub passage_count: i64,
    pub has_chapters: bool,
    pub path: String,
}

#[derive(Clone, Debug, Serialize)]
pub struct VideoInfo {
    pub id: String,
    pub title: String,
    pub url: String,
    pub channel: String,
    pub uploaded_at: String,
    pub duration_s: Option<f64>,
    pub captions: String,
    pub lang: Option<String>,
    pub caption_format: String,
    pub ingested_at: String,
    pub path: String,
    pub chapters: Vec<PublicChapter>,
    pub passage_count: i64,
}

/// A cited passage: the unit the app shows and the CLI quotes.
#[derive(Clone, Debug, Serialize)]
pub struct PassageUnit {
    pub start: f64,
    pub end: f64,
    pub text: String,
    pub url: String,
    pub chapters: Vec<usize>,
    pub passage_index: usize,
}

#[derive(Clone, Debug, Serialize)]
pub struct ContextSpan {
    pub start: f64,
    pub end: f64,
    pub text: String,
    pub url: String,
}

#[derive(Clone, Debug, Serialize)]
pub struct MatchEntry {
    pub start: f64,
    pub end: f64,
    pub text: String,
    pub url: String,
    pub score: f64,
}

#[derive(Clone, Debug, Serialize)]
pub struct SearchHit {
    pub video_id: String,
    pub title: String,
    pub captions: String,
    pub lang: Option<String>,
    pub caption_format: Option<String>,
    pub start: f64,
    pub end: f64,
    pub text: String,
    pub url: String,
    pub score: f64,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub context: Option<ContextSpan>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub matches: Option<Vec<MatchEntry>>,
}

#[derive(Clone, Debug, Serialize)]
pub struct LibraryStats {
    pub videos: i64,
    pub passages: i64,
}

pub struct Library {
    pub dir: PathBuf,
}

impl Library {
    pub fn new(dir: PathBuf) -> Self {
        Self { dir }
    }

    /// `YTMD_DIR` wins, then `~/ytmd`, matching the CLI.
    pub fn default_dir() -> PathBuf {
        if let Some(dir) = std::env::var_os("YTMD_DIR") {
            if !dir.is_empty() {
                return expand_home(&dir.to_string_lossy());
            }
        }
        match std::env::var_os("HOME") {
            Some(home) => PathBuf::from(home).join("ytmd"),
            None => PathBuf::from("ytmd"),
        }
    }

    pub fn db_path(&self) -> PathBuf {
        self.dir.join("ytmd.db")
    }

    pub fn markdown_path(&self, id: &str) -> PathBuf {
        self.dir.join(format!("{}.md", id))
    }

    /// Read-only handle for browsing. Returns `None` when no library exists yet.
    pub fn open_read(&self) -> Result<Option<Connection>> {
        let path = self.db_path();
        if !path.exists() {
            return Ok(None);
        }
        let conn = Connection::open_with_flags(&path, OpenFlags::SQLITE_OPEN_READ_ONLY)
            .map_err(|error| EngineError::new("database_error", error.to_string()))?;
        conn.busy_timeout(Duration::from_secs(30)).ok();
        let version: i64 = conn
            .query_row("PRAGMA user_version", [], |row| row.get(0))
            .unwrap_or(0);
        if version > SCHEMA {
            return Err(EngineError::new(
                "newer_database",
                "This library requires a newer ytmd. Update the CLI.",
            ));
        }
        let has_videos = conn
            .query_row(
                "SELECT 1 FROM sqlite_master WHERE name='videos'",
                [],
                |row| row.get::<_, i64>(0),
            )
            .optional()
            .ok()
            .flatten()
            .is_some();
        if version == 0 && has_videos {
            return Err(legacy_error());
        }
        Ok(Some(conn))
    }

    /// Read-write handle for import and deletion. Creates the schema for a
    /// brand-new library and applies the additive v1→v2 migration.
    pub fn open_write(&self) -> Result<Connection> {
        std::fs::create_dir_all(&self.dir)?;
        let conn = Connection::open(self.db_path())
            .map_err(|error| EngineError::new("database_error", error.to_string()))?;
        conn.busy_timeout(Duration::from_secs(30)).ok();
        conn.pragma_update(None, "foreign_keys", "ON").ok();
        let version: i64 = conn
            .query_row("PRAGMA user_version", [], |row| row.get(0))
            .unwrap_or(0);
        if version > SCHEMA {
            return Err(EngineError::new(
                "newer_database",
                "This library requires a newer ytmd. Update the CLI.",
            ));
        }
        if version == SCHEMA {
            return Ok(conn);
        }
        // Creation and migration happen under one write lock, re-reading the
        // state inside it: parallel first saves must not race to create or
        // migrate, and a half-created schema is never visible.
        conn.execute_batch("BEGIN IMMEDIATE")?;
        let outcome = (|| -> Result<()> {
            let version: i64 = conn.query_row("PRAGMA user_version", [], |row| row.get(0))?;
            if version == SCHEMA {
                return Ok(());
            }
            let has_videos = conn
                .query_row(
                    "SELECT 1 FROM sqlite_master WHERE name='videos'",
                    [],
                    |row| row.get::<_, i64>(0),
                )
                .optional()?
                .is_some();
            if !has_videos {
                return create_schema(&conn);
            }
            if version == 0 {
                return Err(legacy_error());
            }
            migrate_v2(&conn)
        })();
        match outcome {
            Ok(()) => {
                conn.execute_batch("COMMIT")?;
                Ok(conn)
            }
            Err(error) => {
                let _ = conn.execute_batch("ROLLBACK");
                Err(error)
            }
        }
    }

    pub fn stats(&self) -> Result<LibraryStats> {
        let Some(conn) = self.open_read()? else {
            return Ok(LibraryStats {
                videos: 0,
                passages: 0,
            });
        };
        let videos: i64 = conn
            .query_row("SELECT count(*) FROM videos", [], |row| row.get(0))
            .unwrap_or(0);
        let passages: i64 = conn
            .query_row(
                "SELECT count(*) FROM sqlite_master WHERE name='passages'",
                [],
                |row| row.get::<_, i64>(0),
            )
            .optional()
            .ok()
            .flatten()
            .filter(|found| *found == 1)
            .map(|_| {
                conn.query_row("SELECT count(*) FROM passages", [], |row| row.get(0))
                    .unwrap_or(0)
            })
            .unwrap_or(0);
        Ok(LibraryStats { videos, passages })
    }
}

fn legacy_error() -> EngineError {
    EngineError::new(
        "legacy_library",
        "This library predates schema 2. Run any ytmd command in the terminal once to migrate it, then reopen the app.",
    )
}

fn expand_home(value: &str) -> PathBuf {
    if let Some(rest) = value.strip_prefix("~/") {
        if let Some(home) = std::env::var_os("HOME") {
            return PathBuf::from(home).join(rest);
        }
    }
    PathBuf::from(value)
}

fn create_schema(conn: &Connection) -> Result<()> {
    conn.execute_batch(&format!(
        "{}\n\
         CREATE TABLE IF NOT EXISTS passages (id INTEGER PRIMARY KEY, video_id TEXT NOT NULL REFERENCES videos(id) ON DELETE CASCADE, start REAL NOT NULL, end REAL NOT NULL, text TEXT NOT NULL);\n\
         CREATE INDEX IF NOT EXISTS passages_video ON passages(video_id,start);\n\
         CREATE VIRTUAL TABLE IF NOT EXISTS passages_fts USING fts5(text, content='passages', content_rowid='id', tokenize='unicode61');\n\
         CREATE TRIGGER IF NOT EXISTS passages_ai AFTER INSERT ON passages BEGIN INSERT INTO passages_fts(rowid,text) VALUES(new.id,new.text); END;\n\
         CREATE TRIGGER IF NOT EXISTS passages_ad AFTER DELETE ON passages BEGIN INSERT INTO passages_fts(passages_fts,rowid,text) VALUES('delete',old.id,old.text); END;\n\
         PRAGMA user_version={};",
        VIDEO_SCHEMA, SCHEMA
    ))?;
    Ok(())
}

/// Additive v0.4→v0.5 migration: chapters backfill, no data loss.
fn migrate_v2(conn: &Connection) -> Result<()> {
    if !videos_has_column(conn, "chapters_json")? {
        conn.execute("ALTER TABLE videos ADD COLUMN chapters_json TEXT", [])?;
    }
    let mut statement =
        conn.prepare("SELECT id, description, duration_s, chapters_json FROM videos")?;
    let rows: Vec<(String, Option<String>, Option<f64>, Option<String>)> = statement
        .query_map([], |row| {
            Ok((row.get(0)?, row.get(1)?, row.get(2)?, row.get(3)?))
        })?
        .filter_map(|row| row.ok())
        .collect();
    drop(statement);
    for (id, description, duration, chapters_json) in rows {
        if chapters_json
            .as_deref()
            .map_or(false, |value| !value.is_empty())
        {
            continue;
        }
        let chapters =
            crate::chapters::parse_chapters(description.as_deref().unwrap_or(""), duration);
        if !chapters.is_empty() {
            conn.execute(
                "UPDATE videos SET chapters_json=? WHERE id=?",
                rusqlite::params![serde_json::to_string(&chapters).ok(), id],
            )?;
        }
    }
    conn.pragma_update(None, "user_version", SCHEMA)?;
    Ok(())
}

fn row_to_video(row: &rusqlite::Row<'_>) -> rusqlite::Result<VideoRow> {
    Ok(VideoRow {
        id: row.get("id")?,
        title: row.get("title")?,
        channel: row.get::<_, Option<String>>("channel")?.unwrap_or_default(),
        url: row.get("url")?,
        uploaded_at: row
            .get::<_, Option<String>>("uploaded_at")?
            .unwrap_or_default(),
        duration_s: row.get("duration_s")?,
        description: row
            .get::<_, Option<String>>("description")?
            .unwrap_or_default(),
        captions: row.get("captions")?,
        lang: row.get("lang")?,
        ingested_at: row.get("ingested_at")?,
        transcript: row.get("transcript")?,
        cues_json: row
            .get::<_, Option<String>>("cues_json")?
            .unwrap_or_else(|| "[]".to_string()),
        raw_captions: row
            .get::<_, Option<String>>("raw_captions")?
            .unwrap_or_default(),
        caption_format: row
            .get::<_, Option<String>>("caption_format")?
            .unwrap_or_else(|| "legacy".to_string()),
        // Schema-1 libraries have no chapters_json column until their first write.
        chapters_json: match row.get::<_, Option<String>>("chapters_json") {
            Err(rusqlite::Error::InvalidColumnName(_)) => None,
            other => other?,
        },
    })
}

/// Whether `videos` has a column; schema-1 libraries lack `chapters_json`
/// until `open_write` migrates them, and browsing must still work.
fn videos_has_column(conn: &Connection, name: &str) -> Result<bool> {
    let columns: Vec<String> = conn
        .prepare("PRAGMA table_info(videos)")?
        .query_map([], |row| row.get::<_, String>(1))?
        .filter_map(|row| row.ok())
        .collect();
    Ok(columns.iter().any(|column| column == name))
}

/// Resolve an ID, unambiguous ID prefix, or title substring — never SQL
/// wildcard semantics.
pub fn resolve(conn: &Connection, key: &str) -> Result<VideoRow> {
    let key = video_id_pattern()
        .is_match(key)
        .then(|| key.to_string())
        .unwrap_or_else(|| {
            crate::ytdlp::classify_input(key)
                .map(|(_, ident)| ident)
                .unwrap_or_else(|_| key.to_string())
        });
    if let Some(row) = conn
        .query_row("SELECT * FROM videos WHERE id=?", [&key], row_to_video)
        .optional()?
    {
        return Ok(row);
    }
    let escaped = key
        .replace('\\', "\\\\")
        .replace('%', "\\%")
        .replace('_', "\\_");
    let mut statement = conn.prepare(
        "SELECT * FROM videos WHERE id LIKE ? ESCAPE '\\' OR title LIKE ? ESCAPE '\\' LIMIT 11",
    )?;
    let rows: Vec<VideoRow> = statement
        .query_map(
            rusqlite::params![format!("{}%", escaped), format!("%{}%", escaped)],
            row_to_video,
        )?
        .filter_map(|row| row.ok())
        .collect();
    match rows.len() {
        0 => Err(EngineError::new(
            "not_found",
            format!("No saved video matches {:?}.", key),
        )),
        1 => Ok(rows.into_iter().next().expect("one row")),
        _ => Err(EngineError::new(
            "ambiguous_video",
            format!(
                "Use an exact video ID: {}",
                rows.iter()
                    .map(|row| row.id.clone())
                    .collect::<Vec<_>>()
                    .join(", ")
            ),
        )),
    }
}

pub fn cues_of(row: &VideoRow) -> Vec<Cue> {
    serde_json::from_str(&row.cues_json).unwrap_or_default()
}

pub fn passage_count(conn: &Connection, id: &str) -> i64 {
    conn.query_row(
        "SELECT count(*) FROM passages WHERE video_id=?",
        [id],
        |row| row.get(0),
    )
    .unwrap_or(0)
}

pub fn list(
    conn: &Connection,
    query: Option<&str>,
    limit: usize,
    offset: usize,
) -> Result<Vec<VideoSummary>> {
    let literal = query
        .unwrap_or("")
        .replace('\\', "\\\\")
        .replace('%', "\\%")
        .replace('_', "\\_");
    let term = format!("%{}%", literal);
    let chapters = if videos_has_column(conn, "chapters_json")? {
        "chapters_json"
    } else {
        "NULL AS chapters_json"
    };
    let mut statement = conn.prepare(&format!(
        "SELECT id,title,channel,url,lang,captions,duration_s,uploaded_at,ingested_at,caption_format,{},description,
                (SELECT count(*) FROM passages WHERE passages.video_id = videos.id) AS passage_count
         FROM videos
         WHERE title LIKE ? ESCAPE '\\' OR channel LIKE ? ESCAPE '\\' OR id LIKE ? ESCAPE '\\'
         ORDER BY ingested_at DESC,id LIMIT ? OFFSET ?",
        chapters
    ))?;
    let rows = statement.query_map(
        rusqlite::params![term, term, term, limit as i64, offset as i64],
        |row| {
            let chapters_json: Option<String> = row.get("chapters_json")?;
            let description: Option<String> = row.get("description")?;
            let duration_s: Option<f64> = row.get("duration_s")?;
            let id: String = row.get("id")?;
            let has_chapters = chapters_json
                .as_deref()
                .map_or(false, |value| !value.is_empty())
                || !crate::chapters::parse_chapters(
                    description.as_deref().unwrap_or(""),
                    duration_s,
                )
                .is_empty();
            Ok(VideoSummary {
                id: id.clone(),
                title: row.get("title")?,
                channel: row.get::<_, Option<String>>("channel")?.unwrap_or_default(),
                url: row.get("url")?,
                lang: row.get("lang")?,
                captions: row.get("captions")?,
                duration_s,
                uploaded_at: row
                    .get::<_, Option<String>>("uploaded_at")?
                    .unwrap_or_default(),
                ingested_at: row.get("ingested_at")?,
                caption_format: row
                    .get::<_, Option<String>>("caption_format")?
                    .unwrap_or_else(|| "legacy".to_string()),
                passage_count: row.get("passage_count")?,
                has_chapters,
                path: String::new(),
            })
        },
    )?;
    let mut summaries: Vec<VideoSummary> = rows.filter_map(|row| row.ok()).collect();
    for summary in &mut summaries {
        summary.path = String::new();
    }
    Ok(summaries)
}

pub fn info(conn: &Connection, row: &VideoRow) -> VideoInfo {
    // Chapter numbers are 1-based and match the CLI's `info` output.
    let chapters: Vec<PublicChapter> = public_chapters(
        &row.id,
        row.chapters_json.as_deref(),
        &row.description,
        row.duration_s,
    )
    .into_iter()
    .enumerate()
    .map(|(index, chapter)| PublicChapter {
        number: Some(index + 1),
        ..chapter
    })
    .collect();
    VideoInfo {
        id: row.id.clone(),
        title: row.title.clone(),
        url: row.url.clone(),
        channel: row.channel.clone(),
        uploaded_at: row.uploaded_at.clone(),
        duration_s: row.duration_s,
        captions: row.captions.clone(),
        lang: row.lang.clone(),
        caption_format: row.caption_format.clone(),
        ingested_at: row.ingested_at.clone(),
        path: String::new(),
        chapters,
        passage_count: passage_count(conn, &row.id),
    }
}

/// Passages with citation URLs and the chapter numbers each one falls inside.
pub fn cited_passages(row: &VideoRow, cues: &[Cue]) -> Vec<PassageUnit> {
    let chapters = public_chapters(
        &row.id,
        row.chapters_json.as_deref(),
        &row.description,
        row.duration_s,
    );
    captions::passages(cues)
        .into_iter()
        .enumerate()
        .map(|(index, passage)| {
            let numbers = chapters
                .iter()
                .enumerate()
                .filter(|(_, chapter)| {
                    let start_ok = passage.end > chapter.start || passage.start >= chapter.start;
                    let end_ok = chapter
                        .end
                        .map_or(true, |end| end <= chapter.start || passage.start < end);
                    start_ok && end_ok
                })
                .map(|(position, _)| position + 1)
                .collect();
            PassageUnit {
                url: url_for(&row.id, Some(passage.start)),
                start: passage.start,
                end: passage.end,
                text: passage.text,
                chapters: numbers,
                passage_index: index,
            }
        })
        .collect()
}

pub fn insert_passages(conn: &Connection, id: &str, cues: &[Cue]) -> Result<()> {
    conn.execute("DELETE FROM passages WHERE video_id = ?", [id])?;
    let mut statement =
        conn.prepare("INSERT INTO passages(video_id,start,end,text) VALUES (?,?,?,?)")?;
    for passage in captions::passages(cues) {
        statement.execute(rusqlite::params![
            id,
            passage.start,
            passage.end,
            passage.text
        ])?;
    }
    Ok(())
}

/// Saves `row` unless the video already exists, checked inside the write
/// transaction. Returns false when another save got there first, so a
/// non-forced save never replaces captions a parallel save just stored.
pub fn save_if_absent(conn: &mut Connection, row: &VideoRow) -> Result<bool> {
    let transaction = conn.transaction_with_behavior(rusqlite::TransactionBehavior::Immediate)?;
    if transaction
        .query_row("SELECT 1 FROM videos WHERE id=?", [&row.id], |r| {
            r.get::<_, i64>(0)
        })
        .optional()?
        .is_some()
    {
        return Ok(false);
    }
    write_row(&transaction, row)?;
    transaction.commit()?;
    Ok(true)
}

pub fn save(conn: &mut Connection, row: &VideoRow) -> Result<()> {
    let transaction = conn.transaction()?;
    write_row(&transaction, row)?;
    transaction.commit()?;
    Ok(())
}

/// Upserts the video row and replaces its passages inside `transaction`.
fn write_row(transaction: &rusqlite::Transaction, row: &VideoRow) -> Result<()> {
    let cues = cues_of(row);
    transaction.execute(
        "INSERT INTO videos (id,title,channel,url,uploaded_at,duration_s,description,captions,lang,ingested_at,transcript,cues_json,raw_captions,caption_format,chapters_json)
         VALUES (?1,?2,?3,?4,?5,?6,?7,?8,?9,?10,?11,?12,?13,?14,?15)
         ON CONFLICT(id) DO UPDATE SET
            title=excluded.title, channel=excluded.channel, url=excluded.url, uploaded_at=excluded.uploaded_at,
            duration_s=excluded.duration_s, description=excluded.description, captions=excluded.captions,
            lang=excluded.lang, ingested_at=excluded.ingested_at, transcript=excluded.transcript,
            cues_json=excluded.cues_json, raw_captions=excluded.raw_captions, caption_format=excluded.caption_format,
            chapters_json=excluded.chapters_json",
        rusqlite::params![
            row.id,
            row.title,
            row.channel,
            row.url,
            row.uploaded_at,
            row.duration_s,
            row.description,
            row.captions,
            row.lang,
            row.ingested_at,
            row.transcript,
            row.cues_json,
            row.raw_captions,
            row.caption_format,
            row.chapters_json
        ],
    )?;
    insert_passages(transaction, &row.id, &cues)?;
    Ok(())
}

pub fn exists(conn: &Connection, id: &str) -> bool {
    conn.query_row("SELECT 1 FROM videos WHERE id=?", [id], |row| {
        row.get::<_, i64>(0)
    })
    .optional()
    .ok()
    .flatten()
    .is_some()
}

/// Deletion requires the exact 11-character ID, as the CLI does.
pub fn remove(conn: &Connection, library: &Library, key: &str) -> Result<String> {
    if !video_id_pattern().is_match(key) {
        return Err(EngineError::new(
            "invalid_video",
            "Deletion requires the exact 11-character video ID.",
        ));
    }
    // Exact ID only: `resolve` also matches titles, which must never pick
    // a different video to delete.
    if conn.execute("DELETE FROM videos WHERE id=?", [key])? == 0 {
        return Err(EngineError::new(
            "not_found",
            format!("No saved video has the ID {}.", key),
        ));
    }
    let _ = std::fs::remove_file(library.markdown_path(key));
    if let Ok(entries) = std::fs::read_dir(&library.dir) {
        for entry in entries.flatten() {
            let name = entry.file_name().to_string_lossy().to_string();
            if name.starts_with(&format!("{}-", key)) && name.ends_with(".md") {
                let _ = std::fs::remove_file(entry.path());
            }
        }
    }
    Ok(key.to_string())
}

pub fn export_all(conn: &Connection, library: &Library) -> Result<Vec<String>> {
    let mut statement = conn.prepare("SELECT * FROM videos")?;
    let rows: Vec<VideoRow> = statement
        .query_map([], row_to_video)?
        .filter_map(|row| row.ok())
        .collect();
    drop(statement);
    let mut written = Vec::new();
    for row in rows {
        written.push(
            crate::markdown::write_markdown(&library.dir, &row)?
                .to_string_lossy()
                .to_string(),
        );
    }
    Ok(written)
}

/// Turn a person's words into an FTS5 query. Punctuation separates terms; raw
/// FTS operators are never exposed.
pub fn lexical_query(text: &str, matching: &str) -> Result<String> {
    let words: Vec<String> = regex::Regex::new(r"\w+")
        .expect("word regex")
        .find_iter(text)
        .map(|found| found.as_str().to_string())
        .collect();
    // A phrase keeps every word in order; all/any only need each word once.
    let mut tokens: Vec<String> = Vec::new();
    for token in &words {
        if !tokens.contains(token) {
            tokens.push(token.clone());
        }
    }
    if tokens.is_empty() {
        return Err(EngineError::new(
            "invalid_query",
            "Enter at least one search word.",
        ));
    }
    let quoted: Vec<String> = tokens
        .iter()
        .map(|token| format!("\"{}\"", token))
        .collect();
    Ok(match matching {
        "phrase" => format!("\"{}\"", words.join(" ")),
        "any" => quoted.join(" OR "),
        _ => quoted.join(" AND "),
    })
}

pub struct SearchRequest<'a> {
    pub query: &'a str,
    pub matching: &'a str,
    pub video: Option<&'a str>,
    pub channel: Option<&'a str>,
    pub limit: usize,
    pub context: f64,
    pub diverse: bool,
}

/// Lexical, not semantic: BM25 over FTS5 passages, optionally merged with
/// surrounding context. Mirrors `ytmd search`.
pub fn search(conn: &Connection, request: &SearchRequest<'_>) -> Result<Vec<SearchHit>> {
    let query = lexical_query(request.query, request.matching)?;
    let mut sql = String::from(
        "SELECT v.id AS video_id, v.title, v.captions, v.lang, v.caption_format, p.start, p.end, p.text, bm25(passages_fts) AS score
         FROM passages_fts
         JOIN passages p ON p.id=passages_fts.rowid
         JOIN videos v ON v.id=p.video_id
         WHERE passages_fts MATCH ?1",
    );
    // Placeholders are numbered as they are added, so the parameter list and
    // the statement can never disagree about how many values are needed.
    let mut parameters: Vec<rusqlite::types::Value> = vec![query.into()];
    if let Some(video) = request.video {
        parameters.push(video.to_string().into());
        sql.push_str(&format!(" AND v.id=?{}", parameters.len()));
    }
    if let Some(channel) = request.channel {
        parameters.push(channel.to_string().into());
        sql.push_str(&format!(" AND v.channel=?{}", parameters.len()));
    }
    sql.push_str(" ORDER BY score, p.video_id, p.start, p.id");
    if !request.diverse {
        parameters.push((request.limit as i64).into());
        sql.push_str(&format!(" LIMIT ?{}", parameters.len()));
    }

    let mut statement = conn.prepare(&sql)?;
    let mapped = statement.query_map(rusqlite::params_from_iter(parameters.iter()), |row| {
        let video_id: String = row.get("video_id")?;
        let start: f64 = row.get("start")?;
        Ok(SearchHit {
            url: url_for(&video_id, Some(start)),
            video_id,
            title: row.get("title")?,
            captions: row.get("captions")?,
            lang: row.get("lang")?,
            caption_format: row.get("caption_format")?,
            start,
            end: row.get("end")?,
            text: row.get("text")?,
            score: row.get("score")?,
            context: None,
            matches: None,
        })
    })?;
    let rows: Vec<SearchHit> = mapped.filter_map(|row| row.ok()).collect();

    let hits = if request.diverse {
        diverse_hits(rows, request.limit)
    } else {
        rows
    };
    if request.context <= 0.0 || hits.is_empty() {
        return Ok(hits);
    }
    let mut sources: BTreeMap<String, Vec<Cue>> = BTreeMap::new();
    for hit in &hits {
        if sources.contains_key(&hit.video_id) {
            continue;
        }
        let cues: Vec<Cue> = conn
            .query_row(
                "SELECT cues_json FROM videos WHERE id=?",
                [&hit.video_id],
                |row| row.get::<_, Option<String>>(0),
            )
            .optional()?
            .flatten()
            .and_then(|raw| serde_json::from_str(&raw).ok())
            .unwrap_or_default();
        sources.insert(hit.video_id.clone(), cues);
    }
    Ok(merge_search_context(hits, &sources, request.context))
}

fn diverse_hits(rows: Vec<SearchHit>, limit: usize) -> Vec<SearchHit> {
    let mut videos: Vec<(String, Vec<SearchHit>)> = Vec::new();
    for row in rows {
        let position = match videos.iter().position(|(id, _)| id == &row.video_id) {
            Some(position) => position,
            None => {
                videos.push((row.video_id.clone(), Vec::new()));
                videos.len() - 1
            }
        };
        if videos[position].1.len() < limit {
            videos[position].1.push(row);
        }
        if videos.len() == limit {
            break;
        }
    }
    let mut out = Vec::new();
    for rank in 0..limit {
        for (_, hits) in &videos {
            if let Some(hit) = hits.get(rank) {
                out.push(hit.clone());
            }
        }
    }
    out.truncate(limit);
    out
}

struct Span {
    start: f64,
    end: f64,
    hits: Vec<(usize, SearchHit)>,
    cues: std::collections::BTreeSet<usize>,
}

/// Merge overlapping or touching context windows from the same video, keeping
/// the best hit's fields and every original citation.
fn merge_search_context(
    hits: Vec<SearchHit>,
    sources: &BTreeMap<String, Vec<Cue>>,
    context: f64,
) -> Vec<SearchHit> {
    let mut by_video: BTreeMap<String, Vec<Span>> = BTreeMap::new();
    let mut ungrouped: Vec<(usize, SearchHit)> = Vec::new();
    for (rank, hit) in hits.into_iter().enumerate() {
        let empty: Vec<Cue> = Vec::new();
        let cues = sources.get(&hit.video_id).unwrap_or(&empty);
        let lower = (hit.start - context).max(0.0);
        let upper = hit.end + context;
        let nearby: Vec<usize> = cues
            .iter()
            .enumerate()
            .filter(|(_, cue)| (cue.end > lower || cue.start >= lower) && cue.start < upper)
            .map(|(index, _)| index)
            .collect();
        if nearby.is_empty() {
            ungrouped.push((rank, hit));
            continue;
        }
        let start = cues[nearby[0]].start;
        let end = nearby
            .iter()
            .map(|index| cues[*index].end)
            .fold(f64::NEG_INFINITY, f64::max);
        by_video
            .entry(hit.video_id.clone())
            .or_default()
            .push(Span {
                start,
                end,
                hits: vec![(rank, hit)],
                cues: nearby.into_iter().collect(),
            });
    }

    let mut merged: Vec<(usize, SearchHit)> = ungrouped;
    for (video_id, spans) in by_video {
        let mut sorted = spans;
        sorted.sort_by(|a, b| {
            (a.start, a.end)
                .partial_cmp(&(b.start, b.end))
                .unwrap_or(std::cmp::Ordering::Equal)
        });
        let mut combined: Vec<Span> = Vec::new();
        for span in sorted {
            match combined.last_mut() {
                Some(previous) if span.start <= previous.end => {
                    previous.end = previous.end.max(span.end);
                    previous.hits.extend(span.hits);
                    previous.cues.extend(span.cues.iter().copied());
                }
                _ => combined.push(span),
            }
        }
        for span in combined {
            let (rank, best) = span
                .hits
                .iter()
                .min_by_key(|(rank, _)| *rank)
                .map(|(rank, hit)| (*rank, hit.clone()))
                .expect("span has hits");
            let cues = sources.get(&video_id).cloned().unwrap_or_default();
            let nearby: Vec<Cue> = span.cues.iter().map(|index| cues[*index].clone()).collect();
            let mut result = best;
            result.context = Some(ContextSpan {
                start: span.start,
                end: span.end,
                text: captions::transcript(&nearby),
                url: url_for(&video_id, Some(span.start)),
            });
            if span.hits.len() > 1 {
                let mut entries: Vec<(usize, SearchHit)> = span.hits.clone();
                entries.sort_by(|a, b| {
                    (a.1.start, a.0)
                        .partial_cmp(&(b.1.start, b.0))
                        .unwrap_or(std::cmp::Ordering::Equal)
                });
                result.matches = Some(
                    entries
                        .into_iter()
                        .map(|(_, hit)| MatchEntry {
                            start: hit.start,
                            end: hit.end,
                            text: hit.text,
                            url: hit.url,
                            score: hit.score,
                        })
                        .collect(),
                );
            }
            merged.push((rank, result));
        }
    }
    merged.sort_by_key(|(rank, _)| *rank);
    merged.into_iter().map(|(_, hit)| hit).collect()
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::clock::now_iso8601;

    fn library_in_temp(name: &str) -> Library {
        let dir = std::env::temp_dir().join(format!("ytmd-db-{}-{}", name, std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        Library::new(dir)
    }

    fn sample_row(id: &str, cues: &str) -> VideoRow {
        VideoRow {
            id: id.to_string(),
            title: "Sample video".to_string(),
            channel: "Channel".to_string(),
            url: url_for(id, None),
            uploaded_at: "2024-01-01".to_string(),
            duration_s: Some(120.0),
            description: "0:00 Intro\n1:00 Main".to_string(),
            captions: "manual".to_string(),
            lang: Some("en".to_string()),
            ingested_at: now_iso8601(),
            transcript: String::new(),
            cues_json: cues.to_string(),
            raw_captions: "{}".to_string(),
            caption_format: "json3".to_string(),
            chapters_json: None,
        }
    }

    #[test]
    fn creates_schema_that_the_cli_can_read() {
        let library = library_in_temp("create");
        let conn = library.open_write().expect("open");
        let version: i64 = conn
            .query_row("PRAGMA user_version", [], |row| row.get(0))
            .expect("version");
        assert_eq!(version, SCHEMA);
        for name in [
            "videos",
            "passages",
            "passages_fts",
            "passages_ai",
            "passages_ad",
        ] {
            let found: Option<i64> = conn
                .query_row("SELECT 1 FROM sqlite_master WHERE name=?", [name], |row| {
                    row.get(0)
                })
                .optional()
                .expect("query");
            assert!(found.is_some(), "missing {}", name);
        }
        let _ = std::fs::remove_dir_all(&library.dir);
    }

    #[test]
    fn saves_searches_and_removes() {
        let library = library_in_temp("roundtrip");
        let mut conn = library.open_write().expect("open");
        let row = sample_row(
            "DHjqpvDnNGE",
            r#"[{"start":0.0,"end":4.0,"text":"the rollout cache is warm"},{"start":40.0,"end":44.0,"text":"unrelated chatter here"}]"#,
        );
        save(&mut conn, &row).expect("save");
        assert_eq!(passage_count(&conn, "DHjqpvDnNGE"), 2);

        let hits = search(
            &conn,
            &SearchRequest {
                query: "rollout cache",
                matching: "all",
                video: None,
                channel: None,
                limit: 10,
                context: 0.0,
                diverse: false,
            },
        )
        .expect("search");
        assert_eq!(hits.len(), 1);
        assert_eq!(hits[0].video_id, "DHjqpvDnNGE");

        // Punctuation separates terms; FTS operators are not exposed.
        let hits = search(
            &conn,
            &SearchRequest {
                query: "cache NEAR(",
                matching: "any",
                video: None,
                channel: None,
                limit: 10,
                context: 0.0,
                diverse: false,
            },
        )
        .expect("search");
        assert_eq!(hits.len(), 1);

        let with_context = search(
            &conn,
            &SearchRequest {
                query: "rollout",
                matching: "all",
                video: None,
                channel: None,
                limit: 10,
                context: 15.0,
                diverse: false,
            },
        )
        .expect("search");
        assert!(with_context[0].context.is_some());

        assert_eq!(list(&conn, None, 10, 0).expect("list").len(), 1);
        assert_eq!(list(&conn, Some("sample"), 10, 0).expect("list").len(), 1);
        assert_eq!(list(&conn, Some("nope"), 10, 0).expect("list").len(), 0);

        let info = info(&conn, &resolve(&conn, "DHjqpvDnNGE").expect("resolve"));
        assert_eq!(info.chapters.len(), 2);

        let removed = remove(&conn, &library, "DHjqpvDnNGE").expect("remove");
        assert_eq!(removed, "DHjqpvDnNGE");
        assert!(!exists(&conn, "DHjqpvDnNGE"));
        let _ = std::fs::remove_dir_all(&library.dir);
    }

    #[test]
    fn ambiguous_titles_are_rejected() {
        let library = library_in_temp("ambiguous");
        let mut conn = library.open_write().expect("open");
        save(&mut conn, &sample_row("AAAAAAAAAAA", "[]")).expect("save");
        save(&mut conn, &sample_row("BBBBBBBBBBB", "[]")).expect("save");
        let error = resolve(&conn, "Sample").expect_err("ambiguous");
        assert_eq!(error.code, "ambiguous_video");
        let _ = std::fs::remove_dir_all(&library.dir);
    }

    #[test]
    fn read_only_open_reports_missing_library() {
        let library = library_in_temp("missing");
        assert!(library.open_read().expect("open").is_none());
        let _ = std::fs::remove_dir_all(&library.dir);
    }

    #[test]
    fn v1_library_migrates_additively() {
        let library = library_in_temp("migrate");
        std::fs::create_dir_all(&library.dir).expect("dir");
        {
            let conn = Connection::open(library.db_path()).expect("open");
            conn.execute_batch(&format!(
                "{}\nCREATE TABLE passages (id INTEGER PRIMARY KEY, video_id TEXT NOT NULL, start REAL NOT NULL, end REAL NOT NULL, text TEXT NOT NULL);\nCREATE VIRTUAL TABLE passages_fts USING fts5(text, content='passages', content_rowid='id', tokenize='unicode61');\nPRAGMA user_version=1;",
                VIDEO_SCHEMA
            ))
            .expect("schema");
            conn.execute(
                "INSERT INTO videos (id,title,url,captions,ingested_at,transcript,description,duration_s) VALUES ('CCCCCCCCCCC','Old','https://example','manual','2024-01-01','x','0:00 Intro\n2:00 Body',120)",
                [],
            )
            .expect("insert");
        }
        let conn = library.open_write().expect("migrate");
        let version: i64 = conn
            .query_row("PRAGMA user_version", [], |row| row.get(0))
            .expect("version");
        assert_eq!(version, SCHEMA);
        let row = resolve(&conn, "CCCCCCCCCCC").expect("resolve");
        assert!(row
            .chapters_json
            .as_deref()
            .map_or(false, |value| value.contains("Body")));
        let _ = std::fs::remove_dir_all(&library.dir);
    }

    #[test]
    fn remove_needs_an_exact_saved_id_not_a_title_match() {
        let library = library_in_temp("remove-exact");
        let mut conn = library.open_write().expect("open");
        let mut row = sample_row(
            "BBBBBBBBBBB",
            r#"[{"start":0.0,"end":2.0,"text":"hello there"}]"#,
        );
        row.title = "A talk mentioning AAAAAAAAAAA".to_string();
        save(&mut conn, &row).expect("save");
        let error = remove(&conn, &library, "AAAAAAAAAAA").expect_err("no such video");
        assert_eq!(error.code, "not_found");
        assert!(
            exists(&conn, "BBBBBBBBBBB"),
            "a title match must never be deleted"
        );
    }

    #[test]
    fn schema_one_library_without_chapters_column_is_browsable() {
        let library = library_in_temp("schema1");
        std::fs::create_dir_all(&library.dir).expect("dir");
        let conn = Connection::open(library.db_path()).expect("db");
        create_schema(&conn).expect("schema");
        // A real schema-1 library: same tables, no chapters_json column.
        conn.execute_batch("ALTER TABLE videos DROP COLUMN chapters_json; PRAGMA user_version=1;")
            .expect("downgrade to schema 1");
        conn.execute(
            "INSERT INTO videos (id,title,channel,url,uploaded_at,duration_s,description,captions,lang,ingested_at,transcript,cues_json,raw_captions,caption_format)
             VALUES ('CCCCCCCCCCC','Old','Ch','https://www.youtube.com/watch?v=CCCCCCCCCCC','2024-01-01',60,'','manual','en','2024-01-01T00:00:00Z','','[]','{}','json3')",
            [],
        ).expect("insert");
        drop(conn);
        let read = library.open_read().expect("open").expect("exists");
        let listed = list(&read, None, 50, 0).expect("list a schema-1 library");
        assert_eq!(listed.len(), 1);
        let row = resolve(&read, "CCCCCCCCCCC").expect("open a schema-1 video");
        assert!(row.chapters_json.is_none());
    }

    #[test]
    fn phrase_search_keeps_repeated_words() {
        assert_eq!(
            lexical_query("very very good", "phrase").unwrap(),
            "\"very very good\""
        );
        assert_eq!(
            lexical_query("very very good", "all").unwrap(),
            "\"very\" AND \"good\""
        );
    }

    #[test]
    fn save_if_absent_never_replaces_a_parallel_save() {
        let library = library_in_temp("absent");
        let mut conn = library.open_write().expect("open");
        let first = sample_row(
            "DDDDDDDDDDD",
            r#"[{"start":0.0,"end":2.0,"text":"first track"}]"#,
        );
        let mut second = first.clone();
        second.cues_json = r#"[{"start":0.0,"end":2.0,"text":"second track"}]"#.to_string();
        assert!(save_if_absent(&mut conn, &first).expect("first"));
        assert!(!save_if_absent(&mut conn, &second).expect("second"));
        let kept = resolve(&conn, "DDDDDDDDDDD").expect("row");
        assert!(kept.cues_json.contains("first track"));
    }

    #[test]
    fn many_first_opens_at_once_all_succeed() {
        let library = library_in_temp("race");
        let handles: Vec<_> = (0..12)
            .map(|_| {
                let library = Library::new(library.dir.clone());
                std::thread::spawn(move || library.open_write().map(|_| ()))
            })
            .collect();
        for handle in handles {
            handle
                .join()
                .expect("thread")
                .expect("every parallel first open succeeds");
        }
        let conn = library.open_write().expect("open");
        let version: i64 = conn
            .query_row("PRAGMA user_version", [], |row| row.get(0))
            .unwrap();
        assert_eq!(version, SCHEMA);
    }

    #[test]
    fn many_schema_one_migrations_at_once_all_succeed() {
        let library = library_in_temp("race-migrate");
        std::fs::create_dir_all(&library.dir).unwrap();
        let conn = Connection::open(library.db_path()).unwrap();
        create_schema(&conn).unwrap();
        conn.execute_batch("ALTER TABLE videos DROP COLUMN chapters_json; PRAGMA user_version=1;")
            .unwrap();
        drop(conn);
        let handles: Vec<_> = (0..12)
            .map(|_| {
                let library = Library::new(library.dir.clone());
                std::thread::spawn(move || library.open_write().map(|_| ()))
            })
            .collect();
        for handle in handles {
            handle
                .join()
                .expect("thread")
                .expect("every parallel migration succeeds");
        }
    }
}
