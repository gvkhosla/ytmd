//! Library commands: path, list, info, show, import, export, rm, search.

use crate::num::Num;
use crate::store::{self, err, text, Cue, Error, Res, Row};
use crate::{output, Args};
use serde_json::{json, Map, Value};
use ytmd_core::pyjson;

pub fn dispatch(args: &Args) -> Res<i32> {
    match args.command.as_str() {
        "path" => {
            let library = store::path_str(&store::library());
            let data = json!({"library": library, "database": store::path_str(&store::library().join("ytmd.db"))});
            output(&data, args, &library);
            Ok(0)
        }
        "list" => list(args),
        "info" => info(args),
        "show" => show(args),
        "import" => import(args),
        "export" => export(args),
        "rm" => rm(args),
        "search" => search(args),
        "read" => crate::evidence::read(args),
        "context" => crate::evidence::context(args),
        "map" => crate::evidence::map(args),
        "bundle" => crate::evidence::bundle(args),
        "verify" => crate::evidence::verify(args),
        "add" => crate::net::add(args),
        "get" => crate::net::get(args),
        "discover" => crate::net::discover(args),
        "digest" => crate::net::digest(args),
        "skill" => crate::misc::skill(args),
        "doctor" => crate::misc::doctor(args),
        other => err(
            "usage",
            format!(
                "ytmd {} is not available in this build yet; use the Python CLI.",
                other
            ),
        ),
    }
}

/// `datetime.now(timezone.utc).isoformat()`
pub fn now_iso() -> String {
    let now = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .unwrap_or_default();
    let (year, month, day, hour, minute, second) =
        ytmd_core::clock::civil_from_unix(now.as_secs() as i64);
    let micros = now.subsec_micros();
    let fraction = if micros == 0 {
        String::new()
    } else {
        format!(".{:06}", micros)
    };
    format!(
        "{:04}-{:02}-{:02}T{:02}:{:02}:{:02}{}+00:00",
        year, month, day, hour, minute, second, fraction
    )
}

pub fn pick(row: &Row, keys: &[&str]) -> Map<String, Value> {
    keys.iter()
        .map(|key| {
            (
                key.to_string(),
                row.get(*key).cloned().unwrap_or(Value::Null),
            )
        })
        .collect()
}

pub fn md_path(id: &str) -> String {
    store::path_str(&store::library().join(format!("{}.md", id)))
}

fn duration_text(row: &Row) -> Option<String> {
    store::num(row, "duration_s").map(store::timestamp)
}

fn list(args: &Args) -> Res<i32> {
    let query = args.str("query").unwrap_or_default();
    let term = store::like_term(&query);
    let conn = store::connect()?;
    let rows: Vec<Row> = conn
        .prepare(
            "SELECT id,title,channel,url,lang,captions,duration_s,uploaded_at,ingested_at FROM videos
            WHERE title LIKE ? ESCAPE '\\' OR channel LIKE ? ESCAPE '\\' OR id LIKE ? ESCAPE '\\'
            ORDER BY ingested_at DESC,id LIMIT ? OFFSET ?",
        )?
        .query_map(
            rusqlite::params![term, term, term, args.int("limit", 50), args.int("offset", 0)],
            store::read_row,
        )?
        .collect::<Result<_, _>>()?;
    let rows: Vec<Row> = rows
        .into_iter()
        .map(|mut row| {
            row.insert("path".into(), md_path(text(&row, "id")).into());
            row
        })
        .collect();
    let lines: Vec<String> = rows
        .iter()
        .map(|r| {
            let channel = Some(text(r, "channel"))
                .filter(|c| !c.is_empty())
                .unwrap_or("Unknown channel");
            let lang = Some(text(r, "lang"))
                .filter(|l| !l.is_empty())
                .unwrap_or("?");
            let duration = duration_text(r).unwrap_or_else(|| "Unknown duration".into());
            format!(
                "{}  {}\n  {} · {} · {}",
                text(r, "id"),
                text(r, "title"),
                channel,
                lang,
                duration
            )
        })
        .collect();
    let joined = lines.join("\n");
    let shown = if joined.is_empty() {
        "No saved videos match this page. Run: ytmd list or ytmd URL".to_string()
    } else {
        joined
    };
    output(
        &Value::Array(rows.into_iter().map(Value::Object).collect()),
        args,
        &shown,
    );
    Ok(0)
}

pub fn numbered(chapters: Vec<Value>) -> Vec<Value> {
    chapters
        .into_iter()
        .enumerate()
        .map(|(index, mut chapter)| {
            if let Value::Object(map) = &mut chapter {
                map.insert("number".into(), Value::from(index + 1));
            }
            chapter
        })
        .collect()
}

fn info(args: &Args) -> Res<i32> {
    let conn = store::connect()?;
    let row = store::resolve(&conn, &args.str("video").unwrap_or_default())?;
    let chapters = numbered(store::public_chapters(&row));
    let mut data = pick(
        &row,
        &[
            "id",
            "title",
            "url",
            "channel",
            "uploaded_at",
            "duration_s",
            "captions",
            "lang",
            "caption_format",
            "ingested_at",
        ],
    );
    data.insert("path".into(), md_path(text(&row, "id")).into());
    data.insert("chapters".into(), Value::Array(chapters.clone()));
    let kind = format!(
        "{} {}",
        store::py_str(row.get("captions")),
        store::py_str(row.get("lang"))
    )
    .trim()
    .to_string();
    let details: Vec<String> = [
        Some(text(&row, "channel").to_string()).filter(|c| !c.is_empty()),
        duration_text(&row),
        Some(kind),
    ]
    .into_iter()
    .flatten()
    .filter(|part| !part.is_empty())
    .collect();
    let id = text(&row, "id");
    let mut lines = vec![
        format!("# {}", text(&row, "title")),
        text(&row, "url").to_string(),
        String::new(),
        details.join(" · "),
    ];
    if chapters.is_empty() {
        lines.push(String::new());
        lines.push(format!(
            "No chapters found. Read: ytmd show {} --from 0:00 --to 1:00",
            id
        ));
    } else {
        lines.push(String::new());
        lines.push(format!("Chapters (use ytmd read {} --chapter NUMBER):", id));
        for (index, chapter) in chapters.iter().enumerate() {
            lines.push(format!(
                "  {}. {}  {}",
                index + 1,
                store::timestamp(
                    chapter
                        .get("start")
                        .and_then(Num::from_value)
                        .unwrap_or(Num::Int(0))
                ),
                store::py_str(chapter.get("title"))
            ));
        }
    }
    output(&Value::Object(data), args, &lines.join("\n"));
    Ok(0)
}

pub fn check_range(args: &Args) -> Res<()> {
    if let Some(to) = args.float("to") {
        if to <= args.float("start").unwrap_or(0.0) {
            return err("invalid_range", "--to must be later than --from.");
        }
    }
    Ok(())
}

pub fn print_transcript(row: &Row, args: &Args, extra: Option<(&str, Value)>) -> Res<()> {
    let start = args.float("start").unwrap_or(0.0);
    let to = args.float("to");
    let cues = store::window(&store::row_cues(row)?, start, to);
    let id = text(row, "id");
    let selected: Vec<Cue> = store::passages(&cues);
    if args.flag("plain") {
        println!(
            "{}",
            selected
                .iter()
                .map(|c| c.text.as_str())
                .collect::<Vec<_>>()
                .join("\n\n")
        );
        return Ok(());
    }
    let remaining = store::num(row, "duration_s")
        .filter(|d| d.truthy())
        .unwrap_or(Num::Int(0))
        .sub(if start != 0.0 {
            Num::Float(start)
        } else {
            Num::Int(0)
        });
    if !args.json() && to.is_none() && remaining.f() >= 600.0 {
        eprintln!(
            "ytmd: {} transcript. Outline: ytmd info {}",
            store::timestamp(remaining),
            id
        );
    }
    let mut data = pick(
        row,
        &[
            "id",
            "title",
            "url",
            "channel",
            "lang",
            "captions",
            "caption_format",
            "duration_s",
        ],
    );
    data.insert("path".into(), md_path(id).into());
    data.insert("chapters".into(), Value::Array(store::public_chapters(row)));
    let passages: Vec<Value> = selected
        .iter()
        .map(|c| {
            let mut map = match c.value() {
                Value::Object(map) => map,
                _ => Map::new(),
            };
            map.insert("url".into(), store::url_for(id, Some(c.start)).into());
            Value::Object(map)
        })
        .collect();
    data.insert("passages".into(), Value::Array(passages));
    if let Some((key, value)) = extra {
        data.insert(key.into(), value);
    }
    let body: Vec<String> = selected
        .iter()
        .map(|c| format!("[{}] {}", store::timestamp(c.start), c.text))
        .collect();
    let shown = format!(
        "# {}\n{}\n\n{}",
        text(row, "title"),
        text(row, "url"),
        body.join("\n\n")
    );
    output(&Value::Object(data), args, &shown);
    Ok(())
}

fn show(args: &Args) -> Res<i32> {
    check_range(args)?;
    let conn = store::connect()?;
    let row = store::resolve(&conn, &args.str("video").unwrap_or_default())?;
    print_transcript(&row, args, None)?;
    Ok(0)
}

fn export(args: &Args) -> Res<i32> {
    let conn = store::connect()?;
    let rows: Vec<Row> = match args.str("video") {
        Some(video) => vec![store::resolve(&conn, &video)?],
        None => conn
            .prepare("SELECT * FROM videos")?
            .query_map([], store::read_row)?
            .collect::<Result<_, _>>()?,
    };
    let directory = args.str("directory");
    let mut files = Vec::new();
    for row in &rows {
        files.push(Value::from(store::write_markdown(
            row,
            directory.as_deref(),
        )?));
    }
    let count = files.len();
    output(
        &json!({"files": files}),
        args,
        &format!("Exported {} markdown files.", count),
    );
    Ok(0)
}

fn rm(args: &Args) -> Res<i32> {
    let video = args.str("video").unwrap_or_default();
    if !store::is_id(&video) {
        return err(
            "invalid_video",
            "Deletion requires the exact 11-character video ID.",
        );
    }
    let conn = store::connect()?;
    // Exact ID only. A title or prefix match must never choose what to delete.
    let Some(row) = store::fetch_row(&conn, &video)? else {
        return err(
            "not_found",
            format!("No saved video matches {}.", pyjson::str_repr(&video)),
        );
    };
    let id = text(&row, "id").to_string();
    conn.execute("DELETE FROM videos WHERE id=?", [&id])?;
    let root = store::library();
    let _ = std::fs::remove_file(root.join(format!("{}.md", id)));
    if let Ok(entries) = std::fs::read_dir(&root) {
        for entry in entries.flatten() {
            let name = entry.file_name().to_string_lossy().into_owned();
            if name.starts_with(&format!("{}-", id)) && name.ends_with(".md") {
                let _ = std::fs::remove_file(entry.path());
            }
        }
    }
    output(
        &json!({"status": "removed", "id": id}),
        args,
        &format!("Removed {}", id),
    );
    Ok(0)
}

pub fn parse_caption_file(path: &str) -> Res<(Vec<Cue>, String, String)> {
    const MAX_JSON_BYTES: u64 = 5_000_000;
    let dest = store::resolve_path(&store::expand_user(path));
    if !dest.is_file() {
        return err("not_found", format!("File not found: {}", path));
    }
    if std::fs::metadata(&dest)?.len() > MAX_JSON_BYTES {
        return err("invalid_captions", "Caption file is too large.");
    }
    let bytes = std::fs::read(&dest)?;
    let raw = String::from_utf8(bytes).map_err(|error| {
        Error::new(
            "invalid_captions",
            format!("Caption file is not UTF-8: {}", error),
        )
    })?;
    let raw = raw.strip_prefix('\u{feff}').unwrap_or(&raw).to_string();
    let suffix = dest
        .extension()
        .map(|ext| ext.to_string_lossy().into_owned())
        .unwrap_or_default();
    let (cues, format) = ytmd_core::captions::parse_caption_file(&raw, &suffix)
        .map_err(|error| Error::new(&error.code, error.message))?;
    let cues = cues
        .into_iter()
        .map(|c| Cue {
            start: Num::Float(c.start),
            end: Num::Float(c.end),
            text: c.text,
        })
        .collect();
    Ok((cues, raw, format))
}

fn import(args: &Args) -> Res<i32> {
    let key = ytmd_core::youtube::require_video_id(&args.str("video").unwrap_or_default())
        .map_err(|e| Error::new(&e.code, e.message))?;
    let (cues, raw, format) = parse_caption_file(&args.str("path").unwrap_or_default())?;
    if cues.is_empty() {
        return err("invalid_captions", "Caption file contained no timed text.");
    }
    let mut conn = store::connect()?;
    let existing = store::fetch_row(&conn, &key)?;
    if existing.is_some() && !args.flag("force") {
        return err(
            "already_saved",
            "A saved track already exists for this ID. Use --force to replace it.",
        );
    }
    let duration_arg = args.float("duration");
    let derived = duration_arg.is_none();
    let caption_end = cues
        .iter()
        .map(|c| c.end)
        .reduce(|a, b| Num::max(a, b))
        .expect("cues");
    if let Some(duration) = duration_arg {
        if duration < caption_end.f() {
            return err(
                "invalid_captions",
                "Duration cannot end before the last caption.",
            );
        }
    }
    let duration = duration_arg.map_or(caption_end.ceil(), |d| d.ceil() as i64);
    let title = args
        .str("title")
        .filter(|t| !t.is_empty())
        .unwrap_or_else(|| key.clone());
    let lang = args.str("lang").unwrap_or_else(|| "en".into());
    let mut row = Row::new();
    for (k, v) in [
        ("id", Value::from(key.clone())),
        ("title", title.clone().into()),
        ("channel", args.str("channel").unwrap_or_default().into()),
        ("url", store::url_for(&key, None).into()),
        ("uploaded_at", "".into()),
        ("duration_s", duration.into()),
        ("description", "".into()),
        ("captions", "user_supplied".into()),
        ("lang", lang.clone().into()),
        ("ingested_at", now_iso().into()),
        ("transcript", store::transcript(&cues).into()),
        ("cues_json", store::cues_json(&cues).into()),
        ("raw_captions", raw.into()),
        ("caption_format", format.clone().into()),
        ("chapters_json", Value::Null),
    ] {
        row.insert(k.into(), v);
    }
    store::save(&mut conn, &row)?;
    let path = store::write_markdown(&row, None)?;
    let status = if existing.is_some() {
        "replaced"
    } else {
        "imported"
    };
    let data = json!({
        "status": status, "id": key, "title": title, "url": store::url_for(&key, None), "path": path,
        "captions": "user_supplied", "lang": lang, "duration_s": duration, "duration_derived": derived,
        "caption_format": format, "chapters": []
    });
    output(
        &data,
        args,
        &format!(
            "{}: {}\n{}\nUser-supplied {} captions; not publisher provenance.",
            status, title, path, format
        ),
    );
    Ok(0)
}

// ---- search ---------------------------------------------------------------

pub fn lexical_query(text: &str, matching: &str) -> Res<String> {
    let word = regex::Regex::new(r"\w+").expect("word regex");
    let tokens: Vec<&str> = word.find_iter(text).map(|m| m.as_str()).collect();
    if tokens.is_empty() {
        return err("invalid_query", "Enter at least one search word.");
    }
    if matching == "phrase" {
        return Ok(format!("\"{}\"", tokens.join(" ")));
    }
    let mut unique: Vec<&str> = Vec::new();
    for token in tokens {
        if !unique.contains(&token) {
            unique.push(token);
        }
    }
    let joiner = if matching == "all" { " AND " } else { " OR " };
    Ok(unique
        .iter()
        .map(|t| format!("\"{}\"", t))
        .collect::<Vec<_>>()
        .join(joiner))
}

const SEARCH_SQL: &str =
    "SELECT v.id AS video_id,v.title,v.captions,v.lang,v.caption_format,p.start,p.end,p.text,
            bm25(passages_fts) AS score FROM passages_fts
            JOIN passages p ON p.id=passages_fts.rowid JOIN videos v ON v.id=p.video_id
            WHERE passages_fts MATCH ? AND (? IS NULL OR v.id=?) AND (? IS NULL OR v.channel = ?)
            ORDER BY score,p.video_id,p.start,p.id";

fn with_url(mut row: Row) -> Row {
    let url = store::url_for(text(&row, "video_id"), store::num(&row, "start"));
    row.insert("url".into(), url.into());
    row
}

/// Hits for one query; `limit` with `diverse` spreads them across videos.
pub fn search_rows(
    conn: &rusqlite::Connection,
    query: &str,
    video: Option<&str>,
    channel: Option<&str>,
    limit: i64,
    diverse: bool,
) -> Res<Vec<Row>> {
    let params = rusqlite::params![query, video, video, channel, channel];
    if !diverse {
        let rows: Vec<Row> = conn
            .prepare(&format!("{} LIMIT ?", SEARCH_SQL))?
            .query_map(
                rusqlite::params![query, video, video, channel, channel, limit],
                store::read_row,
            )?
            .collect::<Result<_, _>>()?;
        return Ok(rows.into_iter().map(with_url).collect());
    }
    let mut statement = conn.prepare(SEARCH_SQL)?;
    let mut cursor = statement.query(params)?;
    let limit = limit as usize;
    let mut videos: Vec<(String, Vec<Row>)> = Vec::new();
    while let Some(raw) = cursor.next()? {
        let row = store::read_row(raw)?;
        let id = text(&row, "video_id").to_string();
        let index = match videos.iter().position(|(key, _)| *key == id) {
            Some(index) => index,
            None => {
                videos.push((id, Vec::new()));
                videos.len() - 1
            }
        };
        if videos[index].1.len() < limit {
            videos[index].1.push(row);
        }
        if videos.len() == limit {
            break;
        }
    }
    let mut out = Vec::new();
    for rank in 0..limit {
        for (_, hits) in &videos {
            if let Some(hit) = hits.get(rank) {
                out.push(with_url(hit.clone()));
            }
        }
    }
    out.truncate(limit);
    Ok(out)
}

pub fn hit_num(hit: &Row, key: &str) -> Num {
    store::num(hit, key).unwrap_or(Num::Int(0))
}

/// Merge each hit's context window with overlapping ones from the same video,
/// keeping the best-ranked hit's fields and every original citation.
pub fn merge_search_context(
    results: Vec<Row>,
    sources: &[(String, Vec<Cue>)],
    context: i64,
) -> Vec<Row> {
    struct Span {
        start: Num,
        end: Num,
        hits: Vec<(usize, Row)>,
        cues: std::collections::BTreeSet<usize>,
    }
    let cues_of = |id: &str| {
        sources
            .iter()
            .find(|(key, _)| key == id)
            .map(|(_, cues)| cues.as_slice())
            .unwrap_or(&[])
    };
    let mut by_video: Vec<(String, Vec<Span>)> = Vec::new();
    let mut grouped: Vec<(usize, Row)> = Vec::new();
    let context = context as f64;
    for (rank, hit) in results.into_iter().enumerate() {
        let id = text(&hit, "video_id").to_string();
        let cues = cues_of(&id);
        let lower = (hit_num(&hit, "start").f() - context).max(0.0);
        let nearby = store::window_indices(cues, lower, Some(hit_num(&hit, "end").f() + context));
        if nearby.is_empty() {
            grouped.push((rank, hit));
            continue;
        }
        let end = nearby
            .iter()
            .map(|i| cues[*i].end)
            .reduce(|a, b| Num::max(a, b))
            .expect("nearby");
        let span = Span {
            start: cues[nearby[0]].start,
            end,
            hits: vec![(rank, hit)],
            cues: nearby.into_iter().collect(),
        };
        match by_video.iter_mut().find(|(key, _)| *key == id) {
            Some((_, spans)) => spans.push(span),
            None => by_video.push((id, vec![span])),
        }
    }
    for (id, mut spans) in by_video {
        spans.sort_by(|a, b| {
            (a.start.f(), a.end.f())
                .partial_cmp(&(b.start.f(), b.end.f()))
                .unwrap_or(std::cmp::Ordering::Equal)
        });
        let mut merged: Vec<Span> = Vec::new();
        for span in spans {
            match merged.last_mut() {
                Some(previous) if span.start.f() <= previous.end.f() => {
                    previous.end = Num::max(previous.end, span.end);
                    previous.hits.extend(span.hits);
                    previous.cues.extend(span.cues);
                }
                _ => merged.push(span),
            }
        }
        let cues = cues_of(&id);
        for span in merged {
            let (rank, best) = span
                .hits
                .iter()
                .min_by_key(|(rank, _)| *rank)
                .cloned()
                .expect("hits");
            let mut result = best;
            let nearby: Vec<Cue> = span.cues.iter().map(|i| cues[*i].clone()).collect();
            result.insert(
                "context".into(),
                json!({"start": span.start.value(), "end": span.end.value(), "text": store::transcript(&nearby), "url": store::url_for(&id, Some(span.start))}),
            );
            if span.hits.len() > 1 {
                let mut hits = span.hits.clone();
                hits.sort_by(|a, b| {
                    (hit_num(&a.1, "start").f(), a.0)
                        .partial_cmp(&(hit_num(&b.1, "start").f(), b.0))
                        .unwrap_or(std::cmp::Ordering::Equal)
                });
                let matches: Vec<Value> = hits
                    .iter()
                    .map(|(_, hit)| {
                        Value::Object(pick(hit, &["start", "end", "text", "url", "score"]))
                    })
                    .collect();
                result.insert("matches".into(), Value::Array(matches));
            }
            grouped.push((rank, result));
        }
    }
    grouped.sort_by_key(|(rank, _)| *rank);
    grouped.into_iter().map(|(_, hit)| hit).collect()
}

pub struct SearchArgs<'a> {
    pub query: String,
    pub matching: &'a str,
    pub video: Option<String>,
    pub channel: Option<String>,
    pub limit: i64,
    pub diverse: bool,
    pub context: i64,
}

pub fn search_results(search: &SearchArgs) -> Res<Vec<Row>> {
    let query = lexical_query(&search.query, search.matching)?;
    let conn = store::connect()?;
    let key = match &search.video {
        Some(video) if !video.is_empty() => {
            Some(text(&store::resolve(&conn, video)?, "id").to_string())
        }
        _ => None,
    };
    let channel = search
        .channel
        .as_deref()
        .map(str::trim)
        .filter(|c| !c.is_empty());
    let results = search_rows(
        &conn,
        &query,
        key.as_deref(),
        channel,
        search.limit,
        search.diverse,
    )?;
    if search.context == 0 {
        return Ok(results);
    }
    let mut sources: Vec<(String, Vec<Cue>)> = Vec::new();
    for hit in &results {
        let id = text(hit, "video_id");
        if sources.iter().any(|(key, _)| key == id) {
            continue;
        }
        let raw: String =
            conn.query_row("SELECT cues_json FROM videos WHERE id=?", [id], |row| {
                row.get(0)
            })?;
        sources.push((id.to_string(), store::cues_from_json(&raw)?));
    }
    Ok(merge_search_context(results, &sources, search.context))
}

fn search(args: &Args) -> Res<i32> {
    let results = search_results(&SearchArgs {
        query: args.strs("query").join(" "),
        matching: &args.str("match").unwrap_or_else(|| "all".into()),
        video: args.str("video"),
        channel: args.str("channel"),
        limit: args.int("limit", 10),
        diverse: args.flag("diverse"),
        context: args.int("context", 0),
    })?;
    let blocks: Vec<String> = results
        .iter()
        .map(|r| {
            let merged = r
                .get("matches")
                .and_then(Value::as_array)
                .map_or(String::new(), |m| format!(" · {} matches", m.len()));
            let body = r
                .get("context")
                .and_then(|c| c.get("text"))
                .and_then(Value::as_str)
                .unwrap_or(text(r, "text"));
            format!(
                "{}  {} [{}]{}\n{}\n{}",
                text(r, "video_id"),
                text(r, "title"),
                store::timestamp(hit_num(r, "start")),
                merged,
                body,
                text(r, "url")
            )
        })
        .collect();
    let mut shown = blocks.join("\n\n");
    if shown.is_empty() {
        shown = "No matches. Try fewer keywords or --match any; search is lexical, not semantic."
            .into();
    }
    if let Some(top) = results.first() {
        let (start, end) = match top.get("context") {
            Some(Value::Object(span)) => (
                span.get("start")
                    .and_then(Num::from_value)
                    .unwrap_or(Num::Int(0)),
                span.get("end")
                    .and_then(Num::from_value)
                    .unwrap_or(Num::Int(0)),
            ),
            _ => (hit_num(top, "start"), hit_num(top, "end")),
        };
        let from = start.floor().max(0);
        let to = (from + 120).max(end.ceil());
        shown.push_str(&format!(
            "\n\nNext: ytmd show {} --from {} --to {}",
            text(top, "video_id"),
            store::timestamp(Num::Int(from)),
            store::timestamp(Num::Int(to))
        ));
    }
    output(
        &Value::Array(results.into_iter().map(Value::Object).collect()),
        args,
        &shown,
    );
    Ok(0)
}
