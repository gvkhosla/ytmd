//! The library as the Python CLI keeps it: rows as JSON-typed maps (an INTEGER
//! column read back as an int, a REAL as a float), cues and passages, the
//! schema and its migrations, and the generated Markdown view.

use crate::num::Num;
use rusqlite::types::ValueRef;
use rusqlite::{Connection, OptionalExtension};
use serde_json::{Map, Value};
use std::path::{Path, PathBuf};
use std::time::Duration;
use ytmd_core::pyjson;

pub const SCHEMA: i64 = 2;

pub type Row = Map<String, Value>;

#[derive(Debug)]
pub struct Error {
    pub code: String,
    pub message: String,
    pub next: Vec<Value>,
}

pub type Res<T> = Result<T, Error>;

pub fn err<T>(code: &str, message: impl Into<String>) -> Res<T> {
    Err(Error::new(code, message))
}

impl Error {
    pub fn new(code: &str, message: impl Into<String>) -> Self {
        Self {
            code: code.into(),
            message: message.into(),
            next: Vec::new(),
        }
    }
    pub fn with_next(mut self, next: Vec<Value>) -> Self {
        self.next = next;
        self
    }
    pub fn payload(&self) -> Value {
        let mut map = Map::new();
        map.insert("code".into(), self.code.clone().into());
        map.insert("message".into(), self.message.clone().into());
        if !self.next.is_empty() {
            map.insert("next".into(), Value::Array(self.next.clone()));
        }
        Value::Object(map)
    }
}

impl From<rusqlite::Error> for Error {
    fn from(error: rusqlite::Error) -> Self {
        Error::new("operation_failed", error.to_string())
    }
}

impl From<std::io::Error> for Error {
    fn from(error: std::io::Error) -> Self {
        Error::new("operation_failed", error.to_string())
    }
}

// ---- paths ----------------------------------------------------------------

/// `Path(value).expanduser()`.
pub fn expand_user(value: &str) -> PathBuf {
    if value == "~" || value.starts_with("~/") {
        if let Some(home) = std::env::var_os("HOME") {
            return PathBuf::from(home).join(value.trim_start_matches('~').trim_start_matches('/'));
        }
    }
    PathBuf::from(value)
}

/// `Path.resolve()`: absolute, symlinks resolved as far as the path exists.
pub fn resolve_path(path: &Path) -> PathBuf {
    let absolute = if path.is_absolute() {
        path.to_path_buf()
    } else {
        std::env::current_dir().unwrap_or_default().join(path)
    };
    let mut existing = absolute.clone();
    let mut rest: Vec<std::ffi::OsString> = Vec::new();
    loop {
        if let Ok(real) = existing.canonicalize() {
            let mut out = real;
            for part in rest.iter().rev() {
                match part.to_str() {
                    Some("..") => {
                        out.pop();
                    }
                    Some(".") => {}
                    _ => out.push(part),
                }
            }
            return out;
        }
        match (
            existing.file_name().map(|name| name.to_os_string()),
            existing.parent(),
        ) {
            (Some(name), Some(parent)) => {
                rest.push(name);
                existing = parent.to_path_buf();
            }
            _ => return absolute,
        }
    }
}

pub fn library() -> PathBuf {
    let value = std::env::var("YTMD_DIR").unwrap_or_else(|_| "~/ytmd".into());
    resolve_path(&expand_user(&value))
}

pub fn path_str(path: &Path) -> String {
    path.to_string_lossy().into_owned()
}

// ---- rows -----------------------------------------------------------------

pub fn read_row(row: &rusqlite::Row) -> rusqlite::Result<Row> {
    let mut map = Map::new();
    let names: Vec<String> = row
        .as_ref()
        .column_names()
        .iter()
        .map(|name| name.to_string())
        .collect();
    for (index, name) in names.into_iter().enumerate() {
        let value = match row.get_ref(index)? {
            ValueRef::Null => Value::Null,
            ValueRef::Integer(value) => Value::from(value),
            ValueRef::Real(value) => pyjson::float(value),
            ValueRef::Text(text) => Value::String(String::from_utf8_lossy(text).into_owned()),
            ValueRef::Blob(bytes) => Value::String(String::from_utf8_lossy(bytes).into_owned()),
        };
        map.insert(name, value);
    }
    Ok(map)
}

pub fn text<'a>(row: &'a Row, key: &str) -> &'a str {
    row.get(key).and_then(Value::as_str).unwrap_or("")
}

pub fn num(row: &Row, key: &str) -> Option<Num> {
    row.get(key).and_then(Num::from_value)
}

/// Python truthiness of a row value.
pub fn truthy(value: Option<&Value>) -> bool {
    match value {
        None | Some(Value::Null) => false,
        Some(Value::Bool(flag)) => *flag,
        Some(Value::String(text)) => !text.is_empty(),
        Some(Value::Array(items)) => !items.is_empty(),
        Some(Value::Object(map)) => !map.is_empty(),
        Some(Value::Number(_)) => value.and_then(Num::from_value).is_some_and(Num::truthy),
    }
}

/// Python's `str(value)` for a row field in an f-string.
pub fn py_str(value: Option<&Value>) -> String {
    match value {
        None | Some(Value::Null) => "None".into(),
        Some(Value::String(text)) => text.clone(),
        Some(Value::Bool(flag)) => if *flag { "True" } else { "False" }.into(),
        Some(other) => Num::from_value(other).map_or_else(|| other.to_string(), Num::py_str),
    }
}

fn to_sql(value: &Value) -> rusqlite::types::Value {
    match value {
        Value::Null => rusqlite::types::Value::Null,
        Value::Bool(flag) => rusqlite::types::Value::Integer(*flag as i64),
        Value::Number(_) => match Num::from_value(value) {
            Some(Num::Int(int)) => rusqlite::types::Value::Integer(int),
            Some(Num::Float(float)) => rusqlite::types::Value::Real(float),
            None => rusqlite::types::Value::Null,
        },
        Value::String(text) => rusqlite::types::Value::Text(text.clone()),
        other => rusqlite::types::Value::Text(pyjson::compact(other)),
    }
}

// ---- cues and passages ----------------------------------------------------

#[derive(Clone, Debug)]
pub struct Cue {
    pub start: Num,
    pub end: Num,
    pub text: String,
}

impl Cue {
    pub fn value(&self) -> Value {
        let mut map = Map::new();
        map.insert("start".into(), self.start.value());
        map.insert("end".into(), self.end.value());
        map.insert("text".into(), self.text.clone().into());
        Value::Object(map)
    }
}

pub fn cues_from_json(raw: &str) -> Res<Vec<Cue>> {
    let value: Value = serde_json::from_str(raw)
        .map_err(|error| Error::new("operation_failed", error.to_string()))?;
    let mut cues = Vec::new();
    for item in value.as_array().map(Vec::as_slice).unwrap_or_default() {
        let get = |key: &str| item.get(key).and_then(Num::from_value);
        let (Some(start), Some(end)) = (get("start"), get("end")) else {
            return err("operation_failed", "Malformed stored cue.");
        };
        cues.push(Cue {
            start,
            end,
            text: item
                .get("text")
                .and_then(Value::as_str)
                .unwrap_or("")
                .to_string(),
        });
    }
    Ok(cues)
}

pub fn row_cues(row: &Row) -> Res<Vec<Cue>> {
    cues_from_json(text(row, "cues_json"))
}

pub fn cues_json(cues: &[Cue]) -> String {
    pyjson::compact(&Value::Array(cues.iter().map(Cue::value).collect()))
}

pub fn char_len(text: &str) -> usize {
    text.chars().count()
}

/// Group cues into ≤480-character passages, as the CLI indexes and cites them.
pub fn passages(cues: &[Cue]) -> Vec<Cue> {
    let mut result: Vec<Cue> = Vec::new();
    let mut current: Option<Cue> = None;
    for cue in cues {
        if let Some(active) = &current {
            if char_len(&active.text) + char_len(&cue.text) > 480
                || cue.start.f() - active.start.f() >= 30.0
                || cue.start.f() - active.end.f() > 3.0
            {
                result.push(current.take().expect("active"));
            }
        }
        match &mut current {
            None => current = Some(cue.clone()),
            Some(active) => {
                active.end = Num::max(active.end, cue.end);
                active.text.push(' ');
                active.text.push_str(&cue.text);
            }
        }
    }
    result.extend(current);
    result
}

/// Cues overlapping `[start, end)`; zero-duration cues count at their start.
pub fn window_indices(cues: &[Cue], start: f64, end: Option<f64>) -> Vec<usize> {
    cues.iter()
        .enumerate()
        .filter(|(_, c)| {
            (c.end.f() > start || c.start.f() >= start) && end.is_none_or(|end| c.start.f() < end)
        })
        .map(|(index, _)| index)
        .collect()
}

pub fn window(cues: &[Cue], start: f64, end: Option<f64>) -> Vec<Cue> {
    window_indices(cues, start, end)
        .into_iter()
        .map(|index| cues[index].clone())
        .collect()
}

pub fn timestamp(seconds: Num) -> String {
    let total = seconds.trunc().max(0);
    let (hours, rest) = (total / 3600, total % 3600);
    let (minutes, secs) = (rest / 60, rest % 60);
    if hours > 0 {
        format!("{}:{:02}:{:02}", hours, minutes, secs)
    } else {
        format!("{}:{:02}", minutes, secs)
    }
}

pub fn url_for(key: &str, start: Option<Num>) -> String {
    let url = format!("https://www.youtube.com/watch?v={}", key);
    match start {
        None => url,
        Some(start) => format!("{}&t={}s", url, start.trunc()),
    }
}

pub fn transcript(cues: &[Cue]) -> String {
    passages(cues)
        .iter()
        .map(|c| format!("[{}] {}", timestamp(c.start), c.text))
        .collect::<Vec<_>>()
        .join("\n\n")
}

pub fn is_id(value: &str) -> bool {
    ytmd_core::youtube::video_id_pattern().is_match(value)
}

// ---- chapters -------------------------------------------------------------

/// The CLI's `finish_chapters`: dedupe, drop starts past the end, sort, fill ends.
pub fn finish_chapters(
    items: Vec<(f64, String, Option<f64>)>,
    duration: Option<Num>,
) -> Vec<Value> {
    let mut cleaned: Vec<(f64, String, Option<Num>)> = Vec::new();
    let mut seen: Vec<f64> = Vec::new();
    for (start, title, end) in items {
        if seen.contains(&start) || !start.is_finite() || start < 0.0 {
            continue;
        }
        if duration.is_some_and(|duration| start > duration.f()) {
            continue;
        }
        seen.push(start);
        cleaned.push((start, title, end.map(Num::Float)));
    }
    cleaned.sort_by(|a, b| a.0.partial_cmp(&b.0).unwrap_or(std::cmp::Ordering::Equal));
    let starts: Vec<f64> = cleaned.iter().map(|c| c.0).collect();
    cleaned
        .into_iter()
        .enumerate()
        .map(|(index, (start, title, end))| {
            let next = starts
                .get(index + 1)
                .map(|start| Num::Float(*start))
                .or(duration);
            let end = match end {
                None => next.unwrap_or(Num::Float(start)),
                Some(end) if next.is_some_and(|next| end.f() > next.f()) => next.expect("next"),
                Some(end) if end.f() < start => Num::Float(start),
                Some(end) => end,
            };
            let mut map = Map::new();
            map.insert("start".into(), pyjson::float(start));
            map.insert("title".into(), title.into());
            map.insert("end".into(), end.value());
            Value::Object(map)
        })
        .collect()
}

/// Chapters from timestamped description lines; two or more make a list.
pub fn parse_chapters(description: &str, duration: Option<Num>) -> Vec<Value> {
    // The engine finds the best run of lines; ends are recomputed here so an
    // integer duration stays an integer, as the CLI stores it.
    let found = ytmd_core::chapters::parse_chapters(description, None);
    finish_chapters(
        found
            .into_iter()
            .map(|c| (c.start, c.title, None))
            .collect(),
        duration,
    )
}

pub fn public_chapters(row: &Row) -> Vec<Value> {
    let mut chapters: Vec<Value> = Vec::new();
    if let Some(raw) = row.get("chapters_json").and_then(Value::as_str) {
        if !raw.is_empty() {
            if let Ok(Value::Array(items)) = serde_json::from_str::<Value>(raw) {
                chapters = items;
            }
        }
    }
    if chapters.is_empty() {
        chapters = parse_chapters(text(row, "description"), num(row, "duration_s"));
    }
    let id = text(row, "id");
    chapters
        .into_iter()
        .map(|mut chapter| {
            let start = chapter.get("start").and_then(Num::from_value);
            if let Value::Object(map) = &mut chapter {
                map.insert("url".into(), url_for(id, start).into());
            }
            chapter
        })
        .collect()
}

// ---- database -------------------------------------------------------------

const VIDEO_SCHEMA: &str = "CREATE TABLE IF NOT EXISTS videos (
    id TEXT PRIMARY KEY, title TEXT NOT NULL, channel TEXT, url TEXT NOT NULL,
    uploaded_at TEXT, duration_s INTEGER, description TEXT, captions TEXT NOT NULL,
    lang TEXT, ingested_at TEXT NOT NULL, transcript TEXT NOT NULL,
    cues_json TEXT, raw_captions TEXT, caption_format TEXT, chapters_json TEXT)";

pub fn insert_passages(conn: &Connection, key: &str, cues: &[Cue]) -> Res<()> {
    conn.execute("DELETE FROM passages WHERE video_id = ?", [key])?;
    let mut statement =
        conn.prepare("INSERT INTO passages(video_id,start,end,text) VALUES (?,?,?,?)")?;
    for passage in passages(cues) {
        statement.execute(rusqlite::params![
            key,
            to_sql(&passage.start.value()),
            to_sql(&passage.end.value()),
            passage.text
        ])?;
    }
    Ok(())
}

fn legacy_cues(row: &Row) -> Vec<Cue> {
    let pattern = regex::Regex::new(r"\[(\d+(?::\d+){1,2})\]\s*").expect("legacy regex");
    let transcript = text(row, "transcript");
    let mut chunks: Vec<String> = Vec::new();
    let mut last = 0;
    for captures in pattern.captures_iter(transcript) {
        let whole = captures.get(0).expect("match");
        chunks.push(transcript[last..whole.start()].to_string());
        chunks.push(captures[1].to_string());
        last = whole.end();
    }
    chunks.push(transcript[last..].to_string());
    let mut cues: Vec<Cue> = Vec::new();
    if !chunks[0].trim().is_empty() {
        cues.push(Cue {
            start: Num::Float(0.0),
            end: Num::Float(0.0),
            text: chunks[0].trim().to_string(),
        });
    }
    let mut index = 1;
    while index + 1 < chunks.len() {
        let at = crate::args::seconds(&chunks[index]).unwrap_or(0.0);
        cues.push(Cue {
            start: Num::Float(at),
            end: Num::Float(at),
            text: chunks[index + 1].trim().to_string(),
        });
        index += 2;
    }
    let duration = num(row, "duration_s").filter(|d| d.truthy());
    for i in 0..cues.len() {
        let next = cues
            .get(i + 1)
            .map(|c| c.start)
            .or(duration)
            .unwrap_or(cues[i].start);
        cues[i].end = Num::max(cues[i].start, next);
    }
    cues
}

fn migrate_v1(conn: &Connection) -> Res<()> {
    conn.execute(VIDEO_SCHEMA, [])?;
    let columns: Vec<String> = conn
        .prepare("PRAGMA table_info(videos)")?
        .query_map([], |row| row.get::<_, String>(1))?
        .collect::<Result<_, _>>()?;
    for column in [
        "cues_json",
        "raw_captions",
        "caption_format",
        "chapters_json",
    ] {
        if !columns.iter().any(|c| c == column) {
            conn.execute(
                &format!("ALTER TABLE videos ADD COLUMN {} TEXT", column),
                [],
            )?;
        }
    }
    conn.execute_batch(
        "CREATE TABLE passages (id INTEGER PRIMARY KEY, video_id TEXT NOT NULL REFERENCES videos(id) ON DELETE CASCADE, start REAL NOT NULL, end REAL NOT NULL, text TEXT NOT NULL);
         CREATE INDEX passages_video ON passages(video_id,start);
         CREATE VIRTUAL TABLE passages_fts USING fts5(text, content='passages', content_rowid='id', tokenize='unicode61');
         CREATE TRIGGER passages_ai AFTER INSERT ON passages BEGIN INSERT INTO passages_fts(rowid,text) VALUES(new.id,new.text); END;
         CREATE TRIGGER passages_ad AFTER DELETE ON passages BEGIN INSERT INTO passages_fts(passages_fts,rowid,text) VALUES('delete',old.id,old.text); END;",
    )?;
    let rows: Vec<Row> = conn
        .prepare("SELECT * FROM videos")?
        .query_map([], read_row)?
        .collect::<Result<_, _>>()?;
    for row in rows {
        let cues = legacy_cues(&row);
        conn.execute(
            "UPDATE videos SET cues_json=?, caption_format='legacy', captions='unknown' WHERE id=?",
            rusqlite::params![cues_json(&cues), text(&row, "id")],
        )?;
        insert_passages(conn, text(&row, "id"), &cues)?;
    }
    conn.execute_batch("DROP TABLE IF EXISTS videos_fts; PRAGMA user_version=1;")?;
    Ok(())
}

fn migrate_v2(conn: &Connection) -> Res<()> {
    let columns: Vec<String> = conn
        .prepare("PRAGMA table_info(videos)")?
        .query_map([], |row| row.get::<_, String>(1))?
        .collect::<Result<_, _>>()?;
    if !columns.iter().any(|c| c == "chapters_json") {
        conn.execute("ALTER TABLE videos ADD COLUMN chapters_json TEXT", [])?;
    }
    let rows: Vec<Row> = conn
        .prepare("SELECT id, description, duration_s, chapters_json FROM videos")?
        .query_map([], read_row)?
        .collect::<Result<_, _>>()?;
    for row in rows {
        if truthy(row.get("chapters_json")) {
            continue;
        }
        let chapters = parse_chapters(text(&row, "description"), num(&row, "duration_s"));
        if !chapters.is_empty() {
            conn.execute(
                "UPDATE videos SET chapters_json=? WHERE id=?",
                rusqlite::params![pyjson::compact(&Value::Array(chapters)), text(&row, "id")],
            )?;
        }
    }
    conn.execute_batch("PRAGMA user_version=2")?;
    Ok(())
}

/// Open the library, creating or migrating it as the CLI does.
pub fn connect() -> Res<Connection> {
    let root = library();
    std::fs::create_dir_all(&root)?;
    let conn = Connection::open(root.join("ytmd.db"))?;
    conn.busy_timeout(Duration::from_secs(30))?;
    conn.execute_batch("PRAGMA foreign_keys=ON")?;
    let version: i64 = conn.query_row("PRAGMA user_version", [], |row| row.get(0))?;
    if version > SCHEMA {
        return err(
            "newer_database",
            "This library requires a newer ytmd. Update the CLI.",
        );
    }
    if version == SCHEMA {
        return Ok(conn);
    }
    let exists = conn
        .query_row(
            "SELECT 1 FROM sqlite_master WHERE name='videos'",
            [],
            |row| row.get::<_, i64>(0),
        )
        .optional()?
        .is_some();
    if exists && version == 0 {
        let backup = root.join("ytmd.pre-v0.2.db");
        if !backup.exists() {
            conn.execute("VACUUM INTO ?", [path_str(&backup)])?;
        }
    }
    conn.execute_batch("BEGIN IMMEDIATE")?;
    let outcome = (|| -> Res<()> {
        let mut version: i64 = conn.query_row("PRAGMA user_version", [], |row| row.get(0))?;
        if version == SCHEMA {
            return Ok(());
        }
        if version == 0 {
            migrate_v1(&conn)?;
            version = 1;
        }
        if version < 2 {
            migrate_v2(&conn)?;
        }
        Ok(())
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

pub fn save(conn: &mut Connection, row: &Row) -> Res<()> {
    let columns: Vec<&String> = row.keys().collect();
    let sql = format!(
        "INSERT INTO videos ({}) VALUES ({}) ON CONFLICT(id) DO UPDATE SET {}",
        columns
            .iter()
            .map(|c| c.as_str())
            .collect::<Vec<_>>()
            .join(","),
        columns.iter().map(|_| "?").collect::<Vec<_>>().join(","),
        columns
            .iter()
            .filter(|c| c.as_str() != "id")
            .map(|c| format!("{c}=excluded.{c}"))
            .collect::<Vec<_>>()
            .join(",")
    );
    let transaction = conn.transaction()?;
    transaction.execute(&sql, rusqlite::params_from_iter(row.values().map(to_sql)))?;
    insert_passages(&transaction, text(row, "id"), &row_cues(row)?)?;
    transaction.commit()?;
    Ok(())
}

pub fn fetch_row(conn: &Connection, key: &str) -> Res<Option<Row>> {
    Ok(conn
        .query_row("SELECT * FROM videos WHERE id=?", [key], read_row)
        .optional()?)
}

fn like_escape(text: &str) -> String {
    text.replace('\\', "\\\\")
        .replace('%', "\\%")
        .replace('_', "\\_")
}

/// An ID, URL, unambiguous ID prefix or title substring.
pub fn resolve(conn: &Connection, key: &str) -> Res<Row> {
    let key = ytmd_core::youtube::require_video_id(key).unwrap_or_else(|_| key.to_string());
    if let Some(row) = fetch_row(conn, &key)? {
        return Ok(row);
    }
    let escaped = like_escape(&key);
    let rows: Vec<Row> = conn
        .prepare(
            "SELECT * FROM videos WHERE id LIKE ? ESCAPE '\\' OR title LIKE ? ESCAPE '\\' LIMIT 11",
        )?
        .query_map(
            rusqlite::params![format!("{}%", escaped), format!("%{}%", escaped)],
            read_row,
        )?
        .collect::<Result<_, _>>()?;
    match rows.len() {
        0 => err(
            "not_found",
            format!("No saved video matches {}.", pyjson::str_repr(&key)),
        ),
        1 => Ok(rows.into_iter().next().expect("one")),
        _ => err(
            "ambiguous_video",
            format!(
                "Use an exact video ID: {}",
                rows.iter()
                    .map(|r| text(r, "id"))
                    .collect::<Vec<_>>()
                    .join(", ")
            ),
        ),
    }
}

pub fn like_term(query: &str) -> String {
    format!("%{}%", like_escape(query))
}

// ---- Markdown -------------------------------------------------------------

fn html_escape(text: &str) -> String {
    text.replace('&', "&amp;")
        .replace('<', "&lt;")
        .replace('>', "&gt;")
}

pub fn markdown(row: &Row) -> Res<String> {
    let mut lines: Vec<String> = vec!["---".into()];
    for key in [
        "title",
        "id",
        "url",
        "channel",
        "uploaded_at",
        "duration_s",
        "captions",
        "lang",
        "ingested_at",
        "caption_format",
    ] {
        lines.push(format!(
            "{}: {}",
            key,
            pyjson::compact(row.get(key).unwrap_or(&Value::Null))
        ));
    }
    lines.push("source: youtube".into());
    lines.push("---".into());
    lines.push(String::new());
    lines.push(format!(
        "# {}",
        ytmd_core::captions::normalize(text(row, "title"))
    ));
    lines.push(String::new());
    lines.push(text(row, "url").to_string());
    lines.push(String::new());
    let chapters = public_chapters(row);
    if !chapters.is_empty() {
        lines.push("## Chapters".into());
        lines.push(String::new());
        for chapter in &chapters {
            lines.push(format!(
                "[{}]({}) {}",
                timestamp(
                    chapter
                        .get("start")
                        .and_then(Num::from_value)
                        .unwrap_or(Num::Int(0))
                ),
                chapter.get("url").and_then(Value::as_str).unwrap_or(""),
                py_str(chapter.get("title"))
            ));
        }
        lines.push(String::new());
    }
    lines.push("## Transcript".into());
    lines.push(String::new());
    if row.get("caption_format").and_then(Value::as_str) == Some("legacy") {
        lines.push("> Imported from v0.1; timing is approximate and original caption data is unavailable. Re-ingest with --force to recover source captions.".into());
        lines.push(String::new());
    }
    let special = regex::Regex::new(r"([\\`*_{}\[\]])").expect("markdown escape");
    for passage in passages(&row_cues(row)?) {
        let escaped = special
            .replace_all(&html_escape(&passage.text), "\\$1")
            .into_owned();
        lines.push(format!(
            "[{}]({}) {}",
            timestamp(passage.start),
            url_for(text(row, "id"), Some(passage.start)),
            escaped
        ));
        lines.push(String::new());
    }
    Ok(lines.join("\n"))
}

/// Write `ID.md` atomically, then remove older slug filenames.
pub fn write_markdown(row: &Row, dest: Option<&str>) -> Res<String> {
    let id = text(row, "id");
    if !is_id(id) {
        return err(
            "invalid_video",
            "Invalid stored video ID; refusing to write a filename.",
        );
    }
    let root = match dest {
        Some(dest) => resolve_path(&expand_user(dest)),
        None => library(),
    };
    std::fs::create_dir_all(&root)?;
    let path = root.join(format!("{}.md", id));
    let temporary = root.join(format!(".ytmd-{}-{}.tmp", std::process::id(), id));
    let write = || -> std::io::Result<()> {
        use std::io::Write;
        let mut file = std::fs::OpenOptions::new()
            .write(true)
            .create(true)
            .truncate(true)
            .open(&temporary)?;
        file.write_all(
            markdown(row)
                .map_err(|e| std::io::Error::other(e.message))?
                .as_bytes(),
        )?;
        file.sync_all()?;
        std::fs::rename(&temporary, &path)
    };
    let outcome = write();
    if temporary.exists() {
        let _ = std::fs::remove_file(&temporary);
    }
    outcome?;
    if let Ok(entries) = std::fs::read_dir(&root) {
        for entry in entries.flatten() {
            let name = entry.file_name().to_string_lossy().into_owned();
            if name.starts_with(&format!("{}-", id)) && name.ends_with(".md") {
                let _ = std::fs::remove_file(entry.path());
            }
        }
    }
    Ok(path_str(&path))
}
