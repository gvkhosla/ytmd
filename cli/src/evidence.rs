//! Evidence commands: read, context, map, bundle, verify. Evidence IDs,
//! references, digests and read cursors must be byte-identical to the Python
//! CLI's, so bundles and cursors made by either tool work in the other.

use crate::basic::{self, numbered, pick, SearchArgs};
use crate::num::Num;
use crate::store::{self, err, text, Cue, Error, Res, Row};
use crate::{output, Args};
use serde_json::{json, Map, Value};
use sha2::{Digest, Sha256};
use ytmd_core::pyjson;

const BUNDLE_SCHEMA: i64 = 1;
const MAP_SCHEMA: i64 = 1;
const REF_SCHEMA: i64 = 1;
const MAX_BUNDLE_SOURCES: usize = 20;
const MAX_JSON_BYTES: u64 = 5_000_000;
const MAP_SECTION_SECONDS: i64 = 300;

/// `json.dumps(..., sort_keys=True, ensure_ascii=False)`
const SNAPSHOT: pyjson::Style = pyjson::Style {
    indent: None,
    item_separator: ", ",
    key_separator: ": ",
    sort_keys: true,
    ensure_ascii: false,
};

fn n(value: Option<&Value>) -> Num {
    value.and_then(Num::from_value).unwrap_or(Num::Int(0))
}

fn get(row: &Row, key: &str) -> Num {
    n(row.get(key))
}

/// Python `==` between JSON values, with `True == 1` and `60 == 60.0`.
fn py_eq(a: Option<&Value>, b: Option<&Value>) -> bool {
    let as_num = |v: Option<&Value>| match v {
        Some(Value::Bool(flag)) => Some(Num::Int(*flag as i64)),
        Some(other) => Num::from_value(other),
        None => None,
    };
    match (as_num(a), as_num(b)) {
        (Some(x), Some(y)) => x.eq(y),
        _ => a.unwrap_or(&Value::Null) == b.unwrap_or(&Value::Null),
    }
}

pub fn sha256_text(text: &str) -> String {
    sha256_hex(text.as_bytes())
}

pub fn sha256_hex(bytes: &[u8]) -> String {
    Sha256::digest(bytes)
        .iter()
        .map(|b| format!("{:02x}", b))
        .collect()
}

fn slice_chars(text: &str, from: usize, to: usize) -> String {
    text.chars()
        .skip(from)
        .take(to.saturating_sub(from))
        .collect()
}

fn obj(pairs: Vec<(&str, Value)>) -> Value {
    Value::Object(pairs.into_iter().map(|(k, v)| (k.to_string(), v)).collect())
}

// ---- sources and passages -------------------------------------------------

pub fn source_metadata(row: &Row) -> Res<Row> {
    if !store::is_id(text(row, "id")) {
        return err(
            "invalid_video",
            "Invalid stored video ID; refusing to generate continuation commands.",
        );
    }
    let mut data = pick(
        row,
        &[
            "id",
            "title",
            "url",
            "channel",
            "duration_s",
            "lang",
            "captions",
            "caption_format",
        ],
    );
    data.insert(
        "chapters".into(),
        Value::Array(numbered(store::public_chapters(row))),
    );
    let snapshot = pyjson::dumps(
        &json!([
            Value::Object(data.clone()),
            row.get("cues_json").cloned().unwrap_or(Value::Null)
        ]),
        SNAPSHOT,
    );
    data.insert("source_snapshot".into(), sha256_text(&snapshot).into());
    Ok(data)
}

fn snapshot_of(meta: &Row) -> &str {
    text(meta, "source_snapshot")
}

pub fn cited_passages(row: &Row, cues: &[Cue]) -> Vec<Row> {
    let chapters = store::public_chapters(row);
    let id = text(row, "id");
    store::passages(cues)
        .into_iter()
        .map(|p| {
            let numbers: Vec<Value> = chapters
                .iter()
                .enumerate()
                .filter(|(_, c)| {
                    let (start, end) = (n(c.get("start")).f(), n(c.get("end")).f());
                    (p.end.f() > start || p.start.f() >= start)
                        && (end <= start || p.start.f() < end)
                })
                .map(|(i, _)| Value::from(i + 1))
                .collect();
            let mut unit = Row::new();
            unit.insert("start".into(), p.start.value());
            unit.insert("end".into(), p.end.value());
            unit.insert("text".into(), p.text.clone().into());
            unit.insert("url".into(), store::url_for(id, Some(p.start)).into());
            unit.insert("chapters".into(), Value::Array(numbers));
            unit
        })
        .collect()
}

pub fn indexed_passages(row: &Row, cues: Option<&[Cue]>) -> Res<Vec<Row>> {
    let owned;
    let cues = match cues {
        Some(cues) => cues,
        None => {
            owned = store::row_cues(row)?;
            &owned
        }
    };
    Ok(cited_passages(row, cues)
        .into_iter()
        .enumerate()
        .map(|(i, mut unit)| {
            let digest = sha256_text(text(&unit, "text"));
            unit.insert("passage_index".into(), Value::from(i));
            unit.insert("passage_digest".into(), digest.into());
            unit
        })
        .collect())
}

fn identity(unit: &Row) -> (u64, u64, String) {
    (
        get(unit, "start").f().to_bits(),
        get(unit, "end").f().to_bits(),
        text(unit, "text").to_string(),
    )
}

fn bind_passage_identity(units: &mut [Row], catalog: &[Row]) {
    for unit in units.iter_mut() {
        let key = identity(unit);
        match catalog.iter().rev().find(|p| identity(p) == key) {
            Some(found) => {
                unit.insert(
                    "passage_index".into(),
                    found.get("passage_index").cloned().unwrap_or(Value::Null),
                );
                unit.insert(
                    "passage_digest".into(),
                    found.get("passage_digest").cloned().unwrap_or(Value::Null),
                );
            }
            None => {
                let digest = sha256_text(text(unit, "text"));
                unit.insert("passage_index".into(), Value::Null);
                unit.insert("passage_digest".into(), digest.into());
            }
        }
    }
}

pub type Position = (usize, usize);

pub fn budget_page(
    units: &[Row],
    budget: usize,
    position: Position,
) -> Res<(Vec<Row>, usize, Option<Position>)> {
    let (mut index, mut offset) = position;
    let length_of = |u: &Row| store::char_len(text(u, "text"));
    if index > units.len()
        || (index == units.len() && offset != 0)
        || (index < units.len() && offset >= length_of(&units[index]))
    {
        return err(
            "invalid_cursor",
            "Read cursor position is outside this transcript.",
        );
    }
    let mut selected = Vec::new();
    let mut used = 0;
    while index < units.len() && used < budget {
        let unit = &units[index];
        let full = text(unit, "text");
        let length = store::char_len(full);
        let stop = length.min(offset + budget - used);
        let mut item = unit.clone();
        item.insert("text".into(), slice_chars(full, offset, stop).into());
        item.insert("text_from".into(), Value::from(offset));
        item.insert("text_to".into(), Value::from(stop));
        item.insert("text_length".into(), Value::from(length));
        item.insert("partial".into(), Value::Bool(offset > 0 || stop < length));
        selected.push(item);
        used += stop - offset;
        if stop == length {
            index += 1;
            offset = 0;
        } else {
            offset = stop;
        }
    }
    Ok((
        selected,
        used,
        (index < units.len()).then_some((index, offset)),
    ))
}

fn evidence_item(unit: &Row, video_id: &str, snapshot: &str) -> Row {
    let mut item: Row = unit
        .iter()
        .filter(|(k, _)| !matches!(k.as_str(), "passage_index" | "passage_digest" | "video_id"))
        .map(|(k, v)| (k.clone(), v.clone()))
        .collect();
    let unit_text = text(unit, "text");
    let text_from = unit.get("text_from").and_then(Value::as_i64).unwrap_or(0);
    let text_to = unit
        .get("text_to")
        .and_then(Value::as_i64)
        .unwrap_or(store::char_len(unit_text) as i64);
    let passage_index = unit.get("passage_index").cloned().unwrap_or(Value::Null);
    let passage_digest = match unit.get("passage_digest").and_then(Value::as_str) {
        Some(digest) if !digest.is_empty() => digest.to_string(),
        _ => sha256_text(unit_text),
    };
    let id = match &passage_index {
        Value::Null => format!(
            "{}:{}:{}:{}:{}:{}",
            video_id,
            get(unit, "start").py_str(),
            get(unit, "end").py_str(),
            text_from,
            text_to,
            &passage_digest[..12]
        ),
        index => format!("{}:p{}:{}:{}", video_id, index, text_from, text_to),
    };
    item.insert("id".into(), id.into());
    item.insert(
        "ref".into(),
        obj(vec![
            ("schema_version", REF_SCHEMA.into()),
            ("video_id", video_id.into()),
            ("source_snapshot", snapshot.into()),
            ("passage_index", passage_index),
            (
                "passage_start",
                unit.get("start").cloned().unwrap_or(Value::Null),
            ),
            (
                "passage_end",
                unit.get("end").cloned().unwrap_or(Value::Null),
            ),
            ("passage_digest", passage_digest.into()),
            ("text_from", text_from.into()),
            ("text_to", text_to.into()),
            ("digest", sha256_text(unit_text).into()),
        ]),
    );
    item
}

fn budget_metadata(max_chars: i64, used: usize) -> Value {
    obj(vec![
        ("max_chars", max_chars.into()),
        ("used_chars", used.into()),
        ("unit", "unicode_characters".into()),
        ("applies_to", "excerpt_text_only".into()),
    ])
}

fn returned_ranges(items: &[Row]) -> Value {
    Value::Array(
        items
            .iter()
            .map(|p| {
                obj(vec![
                    ("start", p["start"].clone()),
                    ("end", p["end"].clone()),
                    ("partial", p["partial"].clone()),
                ])
            })
            .collect(),
    )
}

fn excerpt_text(items: &[Row]) -> String {
    items
        .iter()
        .map(|p| {
            let partial = if p.get("partial") == Some(&Value::Bool(true)) {
                format!(
                    " (partial text {}:{} of {} characters)",
                    p["text_from"], p["text_to"], p["text_length"]
                )
            } else {
                String::new()
            };
            format!(
                "[{}]{} {}",
                store::timestamp(get(p, "start")),
                partial,
                text(p, "text")
            )
        })
        .collect::<Vec<_>>()
        .join("\n\n")
}

fn read_command(
    video_id: &str,
    chapter: Option<i64>,
    start: Option<Num>,
    end: Option<Num>,
    max_chars: Option<i64>,
) -> String {
    let mut parts = vec!["ytmd".to_string(), "read".into(), video_id.into()];
    if let Some(chapter) = chapter {
        parts.extend(["--chapter".into(), chapter.to_string()]);
    } else if let Some(start) = start {
        let start_i = start.floor().max(0);
        parts.extend(["--from".into(), start_i.to_string()]);
        if let Some(end) = end {
            parts.extend(["--to".into(), (start_i + 1).max(end.ceil()).to_string()]);
        }
    }
    if let Some(max_chars) = max_chars {
        parts.extend(["--max-chars".into(), max_chars.to_string()]);
    }
    parts.push("--json".into());
    parts.join(" ")
}

fn rows_value(rows: Vec<Row>) -> Value {
    Value::Array(rows.into_iter().map(Value::Object).collect())
}

// ---- cursors --------------------------------------------------------------

const B64: &[u8; 64] = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_";

fn encode_cursor(value: &Value) -> String {
    let bytes = pyjson::dumps(value, pyjson::TIGHT).into_bytes();
    let mut out = String::new();
    for chunk in bytes.chunks(3) {
        let b = [
            chunk[0],
            *chunk.get(1).unwrap_or(&0),
            *chunk.get(2).unwrap_or(&0),
        ];
        let n = (b[0] as u32) << 16 | (b[1] as u32) << 8 | b[2] as u32;
        for i in 0..chunk.len() + 1 {
            out.push(B64[(n >> (18 - 6 * i) & 63) as usize] as char);
        }
    }
    out
}

fn decode_b64(token: &str) -> Option<Vec<u8>> {
    if token.len() % 4 == 1 {
        return None;
    }
    let mut out = Vec::new();
    let (mut buffer, mut bits) = (0u32, 0);
    for c in token.bytes() {
        buffer = buffer << 6 | B64.iter().position(|b| *b == c)? as u32;
        bits += 6;
        if bits >= 8 {
            bits -= 8;
            out.push((buffer >> bits) as u8);
            buffer &= (1 << bits) - 1;
        }
    }
    Some(out)
}

fn decode_cursor(token: &str) -> Res<Map<String, Value>> {
    let invalid = || {
        Error::new(
            "invalid_cursor",
            "Invalid read cursor. Start a new read without --cursor.",
        )
    };
    if token.len() > 4096
        || token.is_empty()
        || !token
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || b == b'-' || b == b'_')
    {
        return Err(invalid());
    }
    let bytes = decode_b64(token).ok_or_else(invalid)?;
    let data: Value = serde_json::from_slice(&bytes).map_err(|_| invalid())?;
    let Value::Object(data) = data else {
        return Err(invalid());
    };
    let keys: Vec<&str> = data.keys().map(String::as_str).collect();
    let expect = ["v", "id", "source", "scope", "position"];
    if keys.len() != 5
        || !expect.iter().all(|k| keys.contains(k))
        || data["v"].as_i64() != Some(1)
        || !data["v"].is_i64() && !data["v"].is_u64()
    {
        return Err(invalid());
    }
    let (Value::Object(scope), Value::Array(position)) = (&data["scope"], &data["position"]) else {
        return Err(invalid());
    };
    let scope_keys: Vec<&str> = scope.keys().map(String::as_str).collect();
    if scope_keys.len() != 3
        || !["start", "end", "chapter"]
            .iter()
            .all(|k| scope_keys.contains(k))
        || position.len() != 2
    {
        return Err(invalid());
    }
    if position.iter().any(|p| p.as_u64().is_none()) {
        return Err(invalid());
    }
    let Some(start) = Num::from_value(&scope["start"]).filter(|s| s.is_finite() && s.f() >= 0.0)
    else {
        return Err(invalid());
    };
    match &scope["end"] {
        Value::Null => {}
        end => match Num::from_value(end) {
            Some(end) if end.is_finite() && end.f() > start.f() => {}
            _ => return Err(invalid()),
        },
    }
    match &scope["chapter"] {
        Value::Null => {}
        chapter if chapter.as_i64().is_some_and(|c| c >= 1) && !chapter.is_f64() => {}
        _ => return Err(invalid()),
    }
    if !data["id"].is_string() || !data["source"].is_string() {
        return Err(invalid());
    }
    Ok(data)
}

// ---- read -----------------------------------------------------------------

pub fn read(args: &Args) -> Res<i32> {
    let (start_arg, to, chapter_arg, cursor_arg) = (
        args.float("start"),
        args.float("to"),
        args.opt_int("chapter"),
        args.str("cursor"),
    );
    if cursor_arg.is_some() && (chapter_arg.is_some() || start_arg.is_some() || to.is_some()) {
        return err(
            "usage",
            "--cursor cannot be combined with --chapter, --from, or --to.",
        );
    }
    if chapter_arg.is_some() && (start_arg.is_some() || to.is_some()) {
        return err("usage", "Choose --chapter or a time range, not both.");
    }
    if to.is_some_and(|to| to <= start_arg.unwrap_or(0.0)) {
        return err("invalid_range", "--to must be later than --from.");
    }
    let max_chars = args.int("max_chars", 8000);
    let cursor = match &cursor_arg {
        Some(token) => Some(decode_cursor(token)?),
        None => None,
    };
    let conn = store::connect()?;
    let row = store::resolve(&conn, &args.str("video").unwrap_or_default())?;
    drop(conn);
    let id = text(&row, "id").to_string();
    let mut data = source_metadata(&row)?;
    let snapshot = snapshot_of(&data).to_string();
    let chapters = data["chapters"].as_array().cloned().unwrap_or_default();
    let start_value = match start_arg {
        Some(start) if start != 0.0 => pyjson::float(start),
        _ => Value::from(0),
    };
    let mut scope = obj(vec![
        ("start", start_value),
        ("end", to.map_or(Value::Null, pyjson::float)),
        ("chapter", chapter_arg.map_or(Value::Null, Value::from)),
    ]);
    let mut position: Position = (0, 0);
    let chapter_end = |c: &Value| {
        if n(c.get("end")).f() > n(c.get("start")).f() {
            c["end"].clone()
        } else {
            Value::Null
        }
    };
    if let Some(cursor) = cursor {
        if cursor["id"].as_str() != Some(id.as_str()) {
            return err("invalid_cursor", "This cursor belongs to another video.");
        }
        if cursor["source"].as_str() != Some(snapshot.as_str()) {
            return err(
                "stale_cursor",
                "Saved captions or metadata changed. Start a new read without --cursor.",
            );
        }
        scope = cursor["scope"].clone();
        position = (
            cursor["position"][0].as_u64().unwrap_or(0) as usize,
            cursor["position"][1].as_u64().unwrap_or(0) as usize,
        );
        if let Some(number) = scope["chapter"].as_i64() {
            if number as usize > chapters.len() {
                return err(
                    "invalid_cursor",
                    "Cursor chapter is outside this transcript.",
                );
            }
            let chapter = &chapters[number as usize - 1];
            let end = chapter_end(chapter);
            if !py_eq(scope.get("start"), chapter.get("start"))
                || !py_eq(scope.get("end"), Some(&end))
            {
                return err(
                    "invalid_cursor",
                    "Cursor chapter boundaries do not match this transcript.",
                );
            }
        }
    } else if let Some(number) = chapter_arg {
        if number as usize > chapters.len() {
            return err(
                "invalid_chapter",
                format!(
                    "Choose a chapter from 1 to {}; use ytmd info {}.",
                    chapters.len(),
                    id
                ),
            );
        }
        let chapter = &chapters[number as usize - 1];
        scope["start"] = chapter["start"].clone();
        scope["end"] = chapter_end(chapter);
    }
    let all_cues = store::row_cues(&row)?;
    let scope_end = scope["end"].as_f64();
    let scoped = store::window(&all_cues, n(scope.get("start")).f(), scope_end);
    let mut units = cited_passages(&row, &scoped);
    bind_passage_identity(&mut units, &indexed_passages(&row, Some(&all_cues))?);
    let (selected, used, next_position) = budget_page(&units, max_chars as usize, position)?;
    let selected: Vec<Row> = selected
        .iter()
        .map(|p| evidence_item(p, &id, &snapshot))
        .collect();
    let next_cursor = next_position.map(|(i, o)| {
        encode_cursor(&obj(vec![
            ("v", 1.into()),
            ("id", id.clone().into()),
            ("source", snapshot.clone().into()),
            ("scope", scope.clone()),
            ("position", json!([i, o])),
        ]))
    });
    let next_command = next_cursor.as_ref().map(|c| {
        format!(
            "ytmd read {} --cursor {} --max-chars {} --json",
            id, c, max_chars
        )
    });
    let omissions = obj(vec![
        ("before_page", Value::Bool(position != (0, 0))),
        ("after_page", Value::Bool(next_position.is_some())),
        ("outside_scope", Value::Bool(scoped.len() < all_cues.len())),
    ]);
    let note = "Returned source-passage ranges only, not proof of whole-video review. Partial text retains its original passage timestamps.";
    let ranges = returned_ranges(&selected);
    let excerpt = excerpt_text(&selected);
    for (k, v) in [
        ("scope", scope.clone()),
        ("passages", rows_value(selected)),
        ("returned_ranges", ranges),
        ("budget", budget_metadata(max_chars, used)),
        ("has_more", Value::Bool(next_position.is_some())),
        ("next_cursor", next_cursor.map_or(Value::Null, Value::from)),
        (
            "next_command",
            next_command.clone().map_or(Value::Null, Value::from),
        ),
        ("omissions", omissions.clone()),
        ("coverage_note", note.into()),
    ] {
        data.insert(k.into(), v);
    }
    let mut shown = format!(
        "# {}\n{}\nScope: {}\n\n{}",
        text(&row, "title"),
        text(&row, "url"),
        pyjson::dumps(&scope, pyjson::DEFAULT),
        excerpt
    );
    shown.push_str(&format!(
        "\n\nExcerpt budget: {}/{} characters (metadata excluded).",
        used, max_chars
    ));
    shown.push_str(&format!(
        "\n{}\nOmissions: {}",
        note,
        pyjson::dumps(&omissions, pyjson::DEFAULT)
    ));
    match next_command {
        Some(command) => shown.push_str(&format!("\nNext: {}", command)),
        None => shown.push_str("\nEnd of requested scope; caption gaps may still exist."),
    }
    output(&Value::Object(data), args, &shown);
    Ok(0)
}

// ---- context --------------------------------------------------------------

fn validate_queries(queries: &[String]) -> Res<()> {
    let word = regex::Regex::new(r"\w+").expect("word");
    if queries.is_empty()
        || queries.len() > 8
        || queries
            .iter()
            .any(|q| store::char_len(q) > 200 || !word.is_match(q))
    {
        return err(
            "invalid_query",
            "Use 1–8 queries of at most 200 characters, each containing a search word.",
        );
    }
    Ok(())
}

type Ident = (u64, u64, String);

fn hit_identity(hit: &Row) -> Ident {
    identity(hit)
}

/// Round-robin hits across queries (their BM25 scores aren't comparable).
fn round_robin(
    queries: &[String],
    results: &[Vec<Row>],
    limit: i64,
) -> (Vec<Row>, Vec<(Ident, Vec<String>)>) {
    let mut hits = Vec::new();
    let mut query_map: Vec<(Ident, Vec<String>)> = Vec::new();
    for rank in 0..limit as usize {
        for (query, found) in queries.iter().zip(results) {
            let Some(hit) = found.get(rank) else { continue };
            let key = hit_identity(hit);
            match query_map.iter_mut().find(|(k, _)| *k == key) {
                Some((_, qs)) => {
                    if !qs.contains(query) {
                        qs.push(query.clone());
                    }
                }
                None => {
                    query_map.push((key, vec![query.clone()]));
                    hits.push(hit.clone());
                }
            }
        }
    }
    (hits, query_map)
}

fn retrieval_hits(hits: &[Row], query_map: &[(Ident, Vec<String>)]) -> Value {
    Value::Array(
        hits.iter()
            .map(|h| {
                let key = hit_identity(h);
                let queries = query_map
                    .iter()
                    .find(|(k, _)| *k == key)
                    .map(|(_, q)| q.clone())
                    .unwrap_or_default();
                obj(vec![
                    ("start", h["start"].clone()),
                    ("end", h["end"].clone()),
                    ("url", h["url"].clone()),
                    ("queries", json!(queries)),
                ])
            })
            .collect(),
    )
}

fn context_end(m: &Value, context: i64) -> f64 {
    let (start, end) = (n(m.get("start")), n(m.get("end")));
    let reach = end.add(Num::Int(context));
    if reach.f() > start.f() {
        reach.f()
    } else {
        start.f().next_up()
    }
}

fn group_matches(group: &Row) -> Vec<Value> {
    match group.get("matches") {
        Some(Value::Array(matches)) => matches.clone(),
        _ => vec![Value::Object(group.clone())],
    }
}

pub fn context(args: &Args) -> Res<i32> {
    let queries = args.strs("query");
    let word = regex::Regex::new(r"\w+").expect("word");
    if queries.len() > 8
        || queries
            .iter()
            .any(|q| store::char_len(q) > 200 || !word.is_match(q))
    {
        return err(
            "invalid_query",
            "Use 1–8 queries of at most 200 characters, each containing a search word.",
        );
    }
    let (max_chars, limit, ctx) = (
        args.int("max_chars", 8000),
        args.int("limit", 5),
        args.int("context", 15),
    );
    let matching = args.str("match").unwrap_or_else(|| "all".into());
    let row = store::resolve(&store::connect()?, &args.str("video").unwrap_or_default())?;
    let id = text(&row, "id").to_string();
    let mut data = source_metadata(&row)?;
    let snapshot = snapshot_of(&data).to_string();
    let mut results = Vec::new();
    for query in &queries {
        results.push(basic::search_results(&SearchArgs {
            query: query.clone(),
            matching: &matching,
            video: Some(id.clone()),
            channel: None,
            limit,
            diverse: false,
            context: 0,
        })?);
    }
    let (hits, query_map) = round_robin(&queries, &results, limit);
    let latest = store::resolve(&store::connect()?, &id)?;
    if snapshot_of(&source_metadata(&latest)?) != snapshot {
        return err(
            "source_changed",
            "Saved captions changed during retrieval. Run context again.",
        );
    }
    let cues = store::row_cues(&row)?;
    let grouped = if ctx != 0 {
        basic::merge_search_context(hits.clone(), &[(id.clone(), cues.clone())], ctx)
    } else {
        hits.clone()
    };
    let mut units: Vec<Row> = Vec::new();
    let mut used_cues = std::collections::BTreeSet::new();
    for group in &grouped {
        let mut selected_ids = std::collections::BTreeSet::new();
        for m in group_matches(group) {
            let lower = (n(m.get("start")).f() - ctx as f64).max(0.0);
            selected_ids.extend(store::window_indices(
                &cues,
                lower,
                Some(context_end(&m, ctx)),
            ));
        }
        let fresh: Vec<Cue> = (0..cues.len())
            .filter(|i| selected_ids.contains(i) && !used_cues.contains(i))
            .map(|i| cues[i].clone())
            .collect();
        units.extend(cited_passages(&row, &fresh));
        used_cues.extend(selected_ids);
    }
    bind_passage_identity(&mut units, &indexed_passages(&row, Some(&cues))?);
    let (evidence, used, rest) = budget_page(&units, max_chars as usize, (0, 0))?;
    let evidence: Vec<Row> = evidence
        .iter()
        .map(|p| evidence_item(p, &id, &snapshot))
        .collect();
    let follow_up = rest.map(|(index, _)| {
        let unit = &units[index];
        let (start, end) = (get(unit, "start"), get(unit, "end"));
        let to = end.ceil().max(start.floor() + 1);
        format!(
            "ytmd read {} --from {} --to {} --max-chars {} --json",
            id,
            start.floor(),
            to,
            max_chars
        )
    });
    let unmatched: Vec<&String> = queries
        .iter()
        .zip(&results)
        .filter(|(_, found)| found.is_empty())
        .map(|(q, _)| q)
        .collect();
    let partial = evidence
        .iter()
        .filter(|p| p.get("partial") == Some(&Value::Bool(true)))
        .count();
    let omissions = obj(vec![
        ("candidate_limit_per_query", limit.into()),
        ("unmatched_queries", json!(unmatched)),
        (
            "omitted_passages",
            ((units.len() - evidence.len()) as i64).into(),
        ),
        ("partial_passages", partial.into()),
        ("budget_exhausted", Value::Bool(rest.is_some())),
        ("selection_is_exhaustive", Value::Bool(false)),
    ]);
    let note = "Lexical evidence selection, not a summary or full-video review. Retrieval hits are navigation hints, not necessarily included in the budgeted evidence. Partial text retains source-passage timestamps.";
    let excerpt = excerpt_text(&evidence);
    let ranges = returned_ranges(&evidence);
    for (k, v) in [
        ("queries", json!(queries)),
        ("match", matching.clone().into()),
        ("evidence", rows_value(evidence)),
        ("retrieval_hits", retrieval_hits(&hits, &query_map)),
        ("budget", budget_metadata(max_chars, used)),
        ("returned_ranges", ranges),
        ("omissions", omissions.clone()),
        (
            "next_command",
            follow_up.clone().map_or(Value::Null, Value::from),
        ),
        ("coverage_note", note.into()),
    ] {
        data.insert(k.into(), v);
    }
    let mut shown = format!(
        "# Evidence: {}\n{}\n\n{}",
        text(&row, "title"),
        text(&row, "url"),
        excerpt
    );
    shown.push_str(&format!(
        "\n\nExcerpt budget: {}/{} characters (metadata excluded).\n{}\nOmissions: {}",
        used,
        max_chars,
        note,
        pyjson::compact(&omissions)
    ));
    if let Some(command) = follow_up {
        shown.push_str(&format!("\nNext: {}", command));
    }
    output(&Value::Object(data), args, &shown);
    Ok(0)
}

// ---- map ------------------------------------------------------------------

fn generated_time_sections(duration: Option<Num>) -> Vec<Row> {
    let Some(duration) = duration.filter(|d| d.is_finite() && d.f() > 0.0) else {
        return Vec::new();
    };
    let mut sections = Vec::new();
    let (mut start, mut number) = (Num::Float(0.0), 1);
    while start.f() < duration.f() {
        let end = Num::min(start.add(Num::Int(MAP_SECTION_SECONDS)), duration);
        let mut section = Row::new();
        section.insert("number".into(), Value::from(number));
        section.insert(
            "title".into(),
            format!("{}–{}", store::timestamp(start), store::timestamp(end)).into(),
        );
        section.insert("start".into(), start.value());
        section.insert("end".into(), end.value());
        sections.push(section);
        start = end;
        number += 1;
    }
    sections
}

pub fn map(args: &Args) -> Res<i32> {
    let (max_chars, limit, offset) = (
        args.int("max_chars", 4000),
        args.int("limit", 100),
        args.int("offset", 0),
    );
    let row = store::resolve(&store::connect()?, &args.str("video").unwrap_or_default())?;
    let id = text(&row, "id").to_string();
    let mut data = source_metadata(&row)?;
    let cues = store::row_cues(&row)?;
    let chapters = data["chapters"].as_array().cloned().unwrap_or_default();
    let (kind, raw): (&str, Vec<Row>) = if !chapters.is_empty() {
        let raw = chapters
            .iter()
            .map(|c| {
                obj(vec![
                    ("number", c["number"].clone()),
                    ("title", c["title"].clone()),
                    ("start", c["start"].clone()),
                    ("end", c["end"].clone()),
                ])
            })
            .filter_map(|v| match v {
                Value::Object(map) => Some(map),
                _ => None,
            })
            .collect();
        ("publisher_chapters", raw)
    } else {
        let mut duration = store::num(&row, "duration_s");
        if duration.is_none() && !cues.is_empty() {
            duration = cues.iter().map(|c| c.end).reduce(|a, b| Num::max(a, b));
        }
        ("generated_time_sections", generated_time_sections(duration))
    };
    let total = raw.len();
    let page: Vec<&Row> = raw
        .iter()
        .skip(offset as usize)
        .take(limit as usize)
        .collect();
    let bounds = |s: &Row| {
        let (start, end) = (get(s, "start"), get(s, "end"));
        (start.f(), (end.f() > start.f()).then_some(end.f()))
    };
    let streams: Vec<String> = page
        .iter()
        .map(|s| {
            let (start, end) = bounds(s);
            store::passages(&store::window(&cues, start, end))
                .iter()
                .map(|p| p.text.as_str())
                .collect::<Vec<_>>()
                .join(" ")
        })
        .collect();
    let lengths: Vec<usize> = streams.iter().map(|s| store::char_len(s)).collect();
    let shares = ytmd_core::chapters::fair_string_shares(&lengths, max_chars as usize);
    let mut sections = Vec::new();
    let mut used = 0;
    for ((section, stream), share) in page.iter().zip(&streams).zip(shares) {
        let preview = slice_chars(stream, 0, share);
        let preview_len = store::char_len(&preview);
        used += preview_len;
        let (start, end) = bounds(section);
        let caption_chars: usize = store::window(&cues, start, end)
            .iter()
            .map(|c| store::char_len(&c.text))
            .sum();
        let number = section["number"].as_i64().unwrap_or(0);
        let command = if kind == "publisher_chapters" {
            read_command(&id, Some(number), None, None, None)
        } else {
            read_command(
                &id,
                None,
                Some(get(section, "start")),
                Some(get(section, "end")),
                None,
            )
        };
        sections.push(obj(vec![
            ("number", section["number"].clone()),
            ("title", section["title"].clone()),
            ("start", section["start"].clone()),
            ("end", section["end"].clone()),
            ("caption_chars", caption_chars.into()),
            ("preview", preview.into()),
            (
                "preview_truncated",
                Value::Bool(preview_len < store::char_len(stream)),
            ),
            ("empty", Value::Bool(stream.is_empty())),
            ("read_command", command.into()),
        ]));
    }
    let has_more = (offset as usize + page.len()) < total;
    let next_command = has_more.then(|| {
        format!(
            "ytmd map {} --offset {} --limit {} --max-chars {} --json",
            id,
            offset + limit,
            limit,
            max_chars
        )
    });
    let note = "Section previews are opening excerpts, not summaries or proof of whole-video review. Generated time sections are not publisher chapters.";
    let mut lines = vec![
        format!("# {}", text(&row, "title")),
        text(&row, "url").to_string(),
        String::new(),
        format!("{} ({}):", kind.replace('_', " "), total),
    ];
    for s in &sections {
        lines.push(format!(
            "  {}. {}  {}  ({} chars)",
            s["number"],
            store::timestamp(n(s.get("start"))),
            store::py_str(s.get("title")),
            s["caption_chars"]
        ));
        lines.push(format!("     {}", s["read_command"].as_str().unwrap_or("")));
    }
    if sections.is_empty() {
        lines.push("  No caption sections in this range.".into());
    }
    lines.extend([
        String::new(),
        note.to_string(),
        format!(
            "Preview budget: {}/{} characters (metadata excluded).",
            used, max_chars
        ),
    ]);
    if let Some(command) = &next_command {
        lines.push(format!("Next: {}", command));
    }
    for (k, v) in [
        ("schema_version", MAP_SCHEMA.into()),
        ("video_id", id.clone().into()),
        ("section_kind", kind.into()),
        ("sections", Value::Array(sections)),
        ("total_sections", total.into()),
        ("offset", offset.into()),
        ("limit", limit.into()),
        ("has_more", Value::Bool(has_more)),
        (
            "next_command",
            next_command.map_or(Value::Null, Value::from),
        ),
        ("preview_budget", budget_metadata(max_chars, used)),
        ("coverage_note", note.into()),
    ] {
        data.insert(k.into(), v);
    }
    output(&Value::Object(data), args, &lines.join("\n"));
    Ok(0)
}

// ---- bundle ---------------------------------------------------------------

fn fair_budget_units(
    source_units: &[(String, Vec<Row>)],
    max_chars: usize,
) -> Res<(Vec<Row>, usize, Vec<(String, bool)>)> {
    let active: Vec<&(String, Vec<Row>)> = source_units
        .iter()
        .filter(|(_, units)| !units.is_empty())
        .collect();
    if active.is_empty() || max_chars == 0 {
        return Ok((Vec::new(), 0, Vec::new()));
    }
    let mut selected: Vec<Vec<Row>> = vec![Vec::new(); active.len()];
    let mut cursors: Vec<Position> = vec![(0, 0); active.len()];
    let mut remaining: Vec<bool> = vec![true; active.len()];
    let mut used_total = 0;
    let mut take = |i: usize,
                    budget: usize,
                    selected: &mut Vec<Vec<Row>>,
                    remaining: &mut Vec<bool>|
     -> Res<usize> {
        if budget == 0 || !remaining[i] {
            return Ok(0);
        }
        let (page, got, next) = budget_page(&active[i].1, budget, cursors[i])?;
        selected[i].extend(page);
        used_total += got;
        match next {
            Some(next) if got != 0 => cursors[i] = next,
            _ => remaining[i] = false,
        }
        Ok(got)
    };
    // Sources in their given order. (The Python CLI iterates a set of video IDs here,
    // so which source gets the odd leftover character varies between its runs.)
    let mut leftover = max_chars;
    while leftover > 0 && remaining.iter().any(|r| *r) {
        let open: Vec<usize> = (0..active.len()).filter(|i| remaining[*i]).collect();
        let (each, extra) = (leftover / open.len(), leftover % open.len());
        if each == 0 {
            for i in open {
                if leftover == 0 {
                    break;
                }
                leftover -= take(i, 1, &mut selected, &mut remaining)?;
            }
            continue;
        }
        let mut unused = 0;
        for (j, i) in open.into_iter().enumerate() {
            let grant = each + usize::from(j < extra);
            unused += grant - take(i, grant, &mut selected, &mut remaining)?;
        }
        leftover = unused;
    }
    let mut evidence = Vec::new();
    for (vid, _) in source_units {
        if let Some(i) = active.iter().position(|(key, _)| key == vid) {
            evidence.extend(selected[i].clone());
        }
    }
    let omitted = active
        .iter()
        .zip(&remaining)
        .map(|((vid, _), r)| (vid.clone(), *r))
        .collect();
    Ok((evidence, used_total, omitted))
}

fn overlap_window(start: f64, end: Option<f64>, item_start: f64, item_end: f64) -> bool {
    (item_end > start || item_start >= start) && end.is_none_or(|end| item_start < end)
}

fn bundle_units_from_hits(row: &Row, catalog: &[Row], hits: &[Row], ctx: i64) -> Res<Vec<Row>> {
    if hits.is_empty() {
        return Ok(Vec::new());
    }
    let id = text(row, "id").to_string();
    let grouped = if ctx != 0 {
        basic::merge_search_context(hits.to_vec(), &[(id.clone(), store::row_cues(row)?)], ctx)
    } else {
        hits.to_vec()
    };
    let mut selected: Vec<Row> = Vec::new();
    let mut seen = std::collections::BTreeSet::new();
    for group in &grouped {
        for m in group_matches(group) {
            let start = (n(m.get("start")).f() - ctx as f64).max(0.0);
            let end = context_end(&m, ctx);
            for passage in catalog {
                let index = passage["passage_index"].as_u64().unwrap_or(0);
                if seen.contains(&index) {
                    continue;
                }
                if overlap_window(
                    start,
                    Some(end),
                    get(passage, "start").f(),
                    get(passage, "end").f(),
                ) {
                    seen.insert(index);
                    let mut unit = passage.clone();
                    unit.insert("video_id".into(), id.clone().into());
                    selected.push(unit);
                }
            }
        }
    }
    selected.sort_by(|a, b| {
        (get(a, "start").f(), a["passage_index"].as_u64())
            .partial_cmp(&(get(b, "start").f(), b["passage_index"].as_u64()))
            .unwrap_or(std::cmp::Ordering::Equal)
    });
    Ok(selected)
}

pub fn write_json_atomic(path: &str, data: &Value, overwrite: bool) -> Res<String> {
    let dest = store::resolve_path(&store::expand_user(path));
    if dest.is_dir() {
        return err(
            "invalid_path",
            format!("Refusing to overwrite directory {}.", dest.display()),
        );
    }
    if dest.exists() && !overwrite {
        return err(
            "file_exists",
            format!("Refusing to overwrite {}. Use --overwrite.", dest.display()),
        );
    }
    let parent = dest.parent().map(|p| p.to_path_buf()).unwrap_or_default();
    std::fs::create_dir_all(&parent)?;
    let temporary = parent.join(format!(".ytmd-{}.json", std::process::id()));
    let write = || -> std::io::Result<()> {
        use std::io::Write;
        let mut file = std::fs::File::create(&temporary)?;
        file.write_all(pyjson::pretty(data).as_bytes())?;
        file.write_all(b"\n")?;
        file.sync_all()?;
        std::fs::rename(&temporary, &dest)
    };
    let outcome = write();
    if temporary.exists() {
        let _ = std::fs::remove_file(&temporary);
    }
    outcome?;
    Ok(store::path_str(&dest))
}

pub fn bundle(args: &Args) -> Res<i32> {
    let queries = args.strs("query");
    validate_queries(&queries)?;
    let videos = args.strs("videos");
    let library = args.flag("library");
    if library == !videos.is_empty() {
        return err(
            "usage",
            "Pass explicit saved videos or --library, not both.",
        );
    }
    if videos.len() > MAX_BUNDLE_SOURCES {
        return err(
            "usage",
            format!(
                "Pass at most {} videos, or use --library.",
                MAX_BUNDLE_SOURCES
            ),
        );
    }
    let (max_chars, limit, ctx) = (
        args.int("max_chars", 12000),
        args.int("limit", 5),
        args.int("context", 15),
    );
    let matching = args.str("match").unwrap_or_else(|| "all".into());
    let out = args.str("out");
    if let Some(out) = &out {
        let dest = store::expand_user(out);
        if dest.is_dir() {
            return err(
                "invalid_path",
                format!("Refusing to overwrite directory {}.", dest.display()),
            );
        }
        if dest.exists() && !args.flag("overwrite") {
            return err(
                "file_exists",
                format!("Refusing to overwrite {}. Use --overwrite.", dest.display()),
            );
        }
    }
    let conn = store::connect()?;
    let mut omitted_matching_sources = 0;
    let (rows, mode): (Vec<Row>, &str) = if library {
        let mut matched: Vec<String> = Vec::new();
        for query in &queries {
            let sql =
                "SELECT DISTINCT v.id FROM passages_fts JOIN passages p ON p.id=passages_fts.rowid
            JOIN videos v ON v.id=p.video_id WHERE passages_fts MATCH ? ORDER BY v.id";
            let ids: Vec<String> = conn
                .prepare(sql)?
                .query_map([basic::lexical_query(query, &matching)?], |r| r.get(0))?
                .collect::<Result<_, _>>()?;
            for id in ids {
                if !matched.contains(&id) {
                    matched.push(id);
                }
            }
        }
        omitted_matching_sources = matched.len().saturating_sub(MAX_BUNDLE_SOURCES);
        let mut rows = Vec::new();
        for id in matched.iter().take(MAX_BUNDLE_SOURCES) {
            rows.push(
                store::fetch_row(&conn, id)?
                    .ok_or_else(|| Error::new("operation_failed", "Source vanished."))?,
            );
        }
        (rows, "library")
    } else {
        let mut rows: Vec<Row> = Vec::new();
        for selector in &videos {
            let row = store::resolve(&conn, selector)?;
            if !rows.iter().any(|r| text(r, "id") == text(&row, "id")) {
                rows.push(row);
            }
        }
        (rows, "explicit")
    };
    let ids: Vec<String> = rows.iter().map(|r| text(r, "id").to_string()).collect();
    let mut snapshots: Vec<(Row, Row, Vec<Row>, Vec<Vec<Row>>)> = Vec::new();
    for row in rows {
        let meta = source_metadata(&row)?;
        let catalog = indexed_passages(&row, None)?;
        let mut found = Vec::new();
        for query in &queries {
            let q = basic::lexical_query(query, &matching)?;
            found.push(basic::search_rows(
                &conn,
                &q,
                Some(text(&row, "id")),
                None,
                limit,
                false,
            )?);
        }
        snapshots.push((row, meta, catalog, found));
    }
    for (row, meta, _, _) in &snapshots {
        let current = store::fetch_row(&conn, text(row, "id"))?.ok_or_else(|| {
            Error::new(
                "source_changed",
                "Saved captions changed during retrieval. Run bundle again.",
            )
        })?;
        if snapshot_of(&source_metadata(&current)?) != snapshot_of(meta) {
            return err(
                "source_changed",
                "Saved captions changed during retrieval. Run bundle again.",
            );
        }
    }
    drop(conn);
    let mut query_hits: Vec<(String, bool)> = Vec::new();
    for query in &queries {
        if !query_hits.iter().any(|(q, _)| q == query) {
            query_hits.push((query.clone(), false));
        }
    }
    let mut source_units: Vec<(String, Vec<Row>)> = Vec::new();
    let mut source_results: Vec<Row> = Vec::new();
    for (row, _, catalog, found) in &snapshots {
        let id = text(row, "id").to_string();
        let mut counts = Map::new();
        let mut unmatched_here = Vec::new();
        for (query, hits) in queries.iter().zip(found) {
            counts.insert(query.clone(), hits.len().into());
            if hits.is_empty() {
                unmatched_here.push(query.clone());
            } else if let Some(entry) = query_hits.iter_mut().find(|(q, _)| q == query) {
                entry.1 = true;
            }
        }
        let (hits, query_map) = round_robin(&queries, found, limit);
        let units = bundle_units_from_hits(row, catalog, &hits, ctx)?;
        source_units.push((id.clone(), units));
        let mut result = Row::new();
        result.insert("video_id".into(), id.into());
        result.insert("unmatched_queries".into(), json!(unmatched_here));
        result.insert("candidate_counts".into(), Value::Object(counts));
        result.insert("retrieval_hits".into(), retrieval_hits(&hits, &query_map));
        source_results.push(result);
    }
    let unmatched: Vec<&String> = query_hits
        .iter()
        .filter(|(_, hit)| !hit)
        .map(|(q, _)| q)
        .collect();
    let (selected, used, omitted_budget) = fair_budget_units(&source_units, max_chars as usize)?;
    let mut evidence: Vec<Row> = Vec::new();
    let mut sources_omitted: Vec<String> = Vec::new();
    for ((row, meta, _, _), result) in snapshots.iter().zip(source_results.iter_mut()) {
        let id = text(row, "id");
        let items: Vec<&Row> = selected
            .iter()
            .filter(|p| p.get("video_id").and_then(Value::as_str) == Some(id))
            .collect();
        let finalized: Vec<Row> = items
            .iter()
            .map(|p| evidence_item(p, id, snapshot_of(meta)))
            .collect();
        let omitted = omitted_budget.iter().any(|(vid, o)| vid == id && *o);
        result.insert("omitted_by_budget".into(), Value::Bool(omitted));
        result.insert(
            "partial_passages".into(),
            finalized
                .iter()
                .filter(|p| p.get("partial") == Some(&Value::Bool(true)))
                .count()
                .into(),
        );
        result.insert("returned_passages".into(), finalized.len().into());
        result.insert("next_command".into(), Value::Null);
        if omitted {
            sources_omitted.push(id.to_string());
            let units = &source_units
                .iter()
                .find(|(vid, _)| vid == id)
                .expect("units")
                .1;
            let follow = items.last().copied().or(units.first());
            if let Some(follow) = follow {
                let command = read_command(
                    id,
                    None,
                    Some(get(follow, "start")),
                    Some(get(follow, "end")),
                    Some(max_chars),
                );
                result.insert("next_command".into(), command.into());
            }
        }
        evidence.extend(finalized);
    }
    let sources: Vec<Value> = snapshots
        .iter()
        .map(|(_, meta, _, _)| {
            let mut source = pick(
                meta,
                &[
                    "id",
                    "title",
                    "url",
                    "channel",
                    "duration_s",
                    "lang",
                    "captions",
                    "caption_format",
                    "source_snapshot",
                ],
            );
            source.insert("chapters".into(), meta["chapters"].clone());
            Value::Object(source)
        })
        .collect();
    let omissions = obj(vec![
        ("selection_is_exhaustive", Value::Bool(false)),
        ("budget_exhausted", Value::Bool(!sources_omitted.is_empty())),
        ("sources_omitted_by_budget", json!(sources_omitted)),
        ("omitted_matching_sources", omitted_matching_sources.into()),
    ]);
    let note = "Lexical evidence selection across an explicit source set, not a summary or full-video review. No matches does not prove a topic is absent. Saved bundles are local artifacts, not authenticity proofs.";
    let excerpt = excerpt_text(&evidence);
    let mut data = obj(vec![
        ("schema_version", BUNDLE_SCHEMA.into()),
        ("kind", "ytmd_evidence_bundle".into()),
        (
            "scope",
            obj(vec![("mode", mode.into()), ("video_ids", json!(ids))]),
        ),
        ("queries", json!(queries)),
        ("match", matching.into()),
        ("context", ctx.into()),
        ("sources", Value::Array(sources)),
        ("evidence", rows_value(evidence)),
        (
            "retrieval",
            obj(vec![
                ("candidate_limit_per_query_per_source", limit.into()),
                ("unmatched_queries", json!(unmatched)),
                ("omitted_matching_sources", omitted_matching_sources.into()),
                ("source_results", rows_value(source_results)),
            ]),
        ),
        ("budget", budget_metadata(max_chars, used)),
        ("omissions", omissions.clone()),
        ("coverage_note", note.into()),
    ]);
    if let Some(out) = &out {
        let path = write_json_atomic(out, &data, args.flag("overwrite"))?;
        data["path"] = path.into();
    }
    let listed = if ids.is_empty() {
        "(none)".to_string()
    } else {
        ids.join(", ")
    };
    let mut shown = format!(
        "# Evidence bundle\nSources: {}\nQueries: {}\n\n{}",
        listed,
        queries.join(", "),
        excerpt
    );
    shown.push_str(&format!(
        "\n\nExcerpt budget: {}/{} characters (metadata excluded).\n{}\nOmissions: {}",
        used,
        max_chars,
        note,
        pyjson::compact(&omissions)
    ));
    output(&data, args, &shown);
    Ok(0)
}

// ---- verify ---------------------------------------------------------------

fn load_json_file(path: &str, code: &str) -> Res<Value> {
    let dest = store::resolve_path(&store::expand_user(path));
    if !dest.is_file() {
        return err("not_found", format!("File not found: {}", path));
    }
    if std::fs::metadata(&dest)?.len() > MAX_JSON_BYTES {
        return err(code, "File is too large.");
    }
    let bytes = std::fs::read(&dest)?;
    let raw =
        String::from_utf8(bytes).map_err(|e| Error::new(code, format!("Malformed JSON: {}", e)))?;
    serde_json::from_str(raw.strip_prefix('\u{feff}').unwrap_or(&raw))
        .map_err(|e| Error::new(code, format!("Malformed JSON: {}", e)))
}

fn failure(key: &str, id: Option<&Value>, code: &str, message: String) -> Value {
    obj(vec![
        (key, id.cloned().unwrap_or(Value::Null)),
        ("code", code.into()),
        ("message", message.into()),
    ])
}

fn lookup_passage(row: &Row, reference: &Map<String, Value>) -> Res<Row> {
    let catalog = indexed_passages(row, None)?;
    let matches = |p: &Row| {
        py_eq(p.get("start"), reference.get("passage_start"))
            && py_eq(p.get("end"), reference.get("passage_end"))
            && py_eq(p.get("passage_digest"), reference.get("passage_digest"))
    };
    let index = match reference.get("passage_index") {
        Some(Value::Bool(flag)) => Some(*flag as i64),
        Some(value) if value.is_i64() || value.is_u64() => value.as_i64(),
        _ => None,
    };
    if let Some(index) = index {
        if index >= 0 && (index as usize) < catalog.len() {
            let passage = &catalog[index as usize];
            if matches(passage) {
                return Ok(passage.clone());
            }
            return err(
                "invalid_reference",
                "Evidence reference does not match the saved passage.",
            );
        }
    }
    catalog.into_iter().find(|p| matches(p)).ok_or_else(|| {
        Error::new(
            "invalid_reference",
            "Evidence reference does not match a saved passage.",
        )
    })
}

fn verify_item(item: &Map<String, Value>, rows: &[(String, Row)]) -> Res<Option<Value>> {
    let id = item.get("id");
    let fail = |code: &str, message: String| Ok(Some(failure("id", id, code, message)));
    let Some(Value::Object(reference)) = item.get("ref") else {
        return fail("invalid_reference", "Missing evidence reference.".into());
    };
    let video = reference.get("video_id");
    let Some((_, row)) = rows
        .iter()
        .find(|(key, _)| Some(&Value::from(key.as_str())) == video)
    else {
        return fail(
            "source_missing",
            format!(
                "Source {} is not in the local library.",
                store::py_str(video)
            ),
        );
    };
    let video_id = text(row, "id");
    if !py_eq(
        Some(&Value::from(snapshot_of(&source_metadata(row)?))),
        reference.get("source_snapshot"),
    ) {
        return fail(
            "source_stale",
            format!(
                "Saved captions for {} changed since this evidence was captured.",
                video_id
            ),
        );
    }
    let passage = match lookup_passage(row, reference) {
        Ok(passage) => passage,
        Err(error) => return fail(&error.code, error.message),
    };
    let full = text(&passage, "text");
    let offset = |key: &str| match reference.get(key) {
        Some(value) if value.is_i64() || value.is_u64() => value.as_i64(),
        _ => None,
    };
    let (Some(start), Some(end)) = (offset("text_from"), offset("text_to")) else {
        return fail("invalid_reference", "Evidence offsets are invalid.".into());
    };
    if start < 0 || end < start || end as usize > store::char_len(full) {
        return fail("invalid_reference", "Evidence offsets are invalid.".into());
    }
    let slice = slice_chars(full, start as usize, end as usize);
    if item.get("text") != Some(&Value::from(slice.as_str())) {
        return fail(
            "excerpt_mismatch",
            "Returned excerpt does not match the saved passage slice.".into(),
        );
    }
    if !py_eq(
        Some(&Value::from(sha256_text(&slice))),
        reference.get("digest"),
    ) || !py_eq(
        Some(&Value::from(sha256_text(full))),
        reference.get("passage_digest"),
    ) {
        return fail(
            "excerpt_mismatch",
            "Evidence digest does not match the excerpt text.".into(),
        );
    }
    if item.get("url")
        != Some(&Value::from(store::url_for(
            video_id,
            Some(get(&passage, "start")),
        )))
    {
        return fail(
            "invalid_reference",
            "Timestamp URL does not match the referenced source passage.".into(),
        );
    }
    Ok(None)
}

pub fn verify(args: &Args) -> Res<i32> {
    let bundle = load_json_file(&args.str("bundle").unwrap_or_default(), "invalid_bundle")?;
    let one = Value::from(1);
    let valid = bundle.get("kind").and_then(Value::as_str) == Some("ytmd_evidence_bundle")
        && py_eq(
            bundle.get("schema_version"),
            Some(&Value::from(BUNDLE_SCHEMA)),
        );
    if !bundle.is_object() || !valid {
        return err("invalid_bundle", "Not a ytmd evidence bundle.");
    }
    let Some(Value::Array(evidence)) = bundle.get("evidence") else {
        return err("invalid_bundle", "Bundle evidence must be a list.");
    };
    let mut seen: Vec<&str> = Vec::new();
    for item in evidence {
        let Some(id) = item
            .get("id")
            .and_then(Value::as_str)
            .filter(|_| item.is_object())
        else {
            return err("invalid_bundle", "Every evidence item needs a string id.");
        };
        if seen.contains(&id) {
            return err("invalid_bundle", format!("Duplicate evidence id {}.", id));
        }
        seen.push(id);
        match item.get("ref") {
            Some(Value::Object(reference))
                if py_eq(reference.get("schema_version"), Some(&one)) => {}
            _ => return err("invalid_bundle", "Evidence reference schema is invalid."),
        }
    }
    let conn = store::connect()?;
    let mut rows: Vec<(String, Row)> = Vec::new();
    for item in evidence {
        if let Some(key) = item["ref"].get("video_id").and_then(Value::as_str) {
            if !rows.iter().any(|(k, _)| k == key) && store::is_id(key) {
                if let Some(row) = store::fetch_row(&conn, key)? {
                    rows.push((key.to_string(), row));
                }
            }
        }
    }
    drop(conn);
    let (mut integrity, mut library) = (Vec::new(), Vec::new());
    for item in evidence {
        if let Some(found) = verify_item(item.as_object().expect("object"), &rows)? {
            if found["code"] == "invalid_reference" {
                integrity.push(found);
            } else {
                library.push(found);
            }
        }
    }
    let claims_path = args.str("claims").filter(|c| !c.is_empty());
    let mut report: Vec<Value> = Vec::new();
    if let Some(path) = &claims_path {
        let claims = load_json_file(path, "invalid_bundle")?;
        let quotes = match (&claims, claims.get("schema_version")) {
            (Value::Object(_), version) if py_eq(version, Some(&one)) => {
                claims.get("quotes").and_then(Value::as_array)
            }
            _ => None,
        };
        let Some(quotes) = quotes else {
            return err(
                "invalid_bundle",
                "Claims file must be schema_version 1 with a quotes list.",
            );
        };
        for entry in quotes {
            let (eid, quote) = (
                entry.get("evidence_id").and_then(Value::as_str),
                entry.get("quote").and_then(Value::as_str),
            );
            let (Some(eid), Some(quote)) = (eid.filter(|_| entry.is_object()), quote) else {
                report.push(failure(
                    "evidence_id",
                    None,
                    "invalid_reference",
                    "Each claim needs evidence_id and quote strings.".into(),
                ));
                continue;
            };
            let id = Value::from(eid);
            let item = evidence
                .iter()
                .rev()
                .find(|item| item.get("id").and_then(Value::as_str) == Some(eid));
            report.push(match item {
                None => failure(
                    "evidence_id",
                    Some(&id),
                    "invalid_reference",
                    "Quote refers to an evidence id that is not in the bundle.".into(),
                ),
                Some(item)
                    if !item
                        .get("text")
                        .and_then(Value::as_str)
                        .unwrap_or("")
                        .contains(quote) =>
                {
                    failure(
                        "evidence_id",
                        Some(&id),
                        "quote_not_in_evidence",
                        "Quote is not an exact contiguous substring of the referenced excerpt."
                            .into(),
                    )
                }
                Some(_) => failure(
                    "evidence_id",
                    Some(&id),
                    "ok",
                    "Exact quote present in referenced excerpt.".into(),
                ),
            });
        }
    }
    let failed_quotes: Vec<Value> = report
        .iter()
        .filter(|c| c["code"] != "ok")
        .cloned()
        .collect();
    let ok = integrity.is_empty() && library.is_empty() && failed_quotes.is_empty();
    let note = "Source-text verification only. This does not certify speaker facts, paraphrases, or that enough of the video was read.";
    let mut lines = vec![
        if ok {
            "verified"
        } else {
            "verification failed"
        }
        .to_string(),
        note.to_string(),
    ];
    for (group, label) in [
        (&integrity, "integrity"),
        (&library, "library"),
        (&failed_quotes, "quotes"),
    ] {
        for f in group.iter() {
            let who = match f.get("id") {
                Some(id) if store::truthy(Some(id)) => store::py_str(Some(id)),
                _ => store::py_str(f.get("evidence_id")),
            };
            lines.push(format!(
                "{}: {}: {}: {}",
                label,
                store::py_str(f.get("code")),
                who,
                store::py_str(f.get("message"))
            ));
        }
    }
    let data = obj(vec![
        ("schema_version", 1.into()),
        ("kind", "ytmd_verification".into()),
        ("ok", Value::Bool(ok)),
        (
            "bundle_integrity",
            obj(vec![
                ("ok", Value::Bool(integrity.is_empty())),
                ("failures", Value::Array(integrity)),
            ]),
        ),
        (
            "library_match",
            obj(vec![
                ("ok", Value::Bool(library.is_empty())),
                ("failures", Value::Array(library)),
            ]),
        ),
        (
            "quotes",
            obj(vec![
                ("checked", Value::Bool(claims_path.is_some())),
                ("failures", Value::Array(failed_quotes)),
                ("results", Value::Array(report)),
            ]),
        ),
        ("coverage_note", note.into()),
    ]);
    output(&data, args, &lines.join("\n"));
    Ok(if ok { 0 } else { 1 })
}
