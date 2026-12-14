//! YouTube inputs without any I/O: video ID and URL classification and the
//! canonical watch URL. Pure, so it builds for every target, the web included.

use crate::error::{EngineError, Result};
use regex::Regex;
use serde::{Deserialize, Serialize};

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
