//! Caption parsing: JSON3, WebVTT, and SRT, plus the passage grouping the CLI
//! uses. Ported from the Python CLI so saved tracks stay byte-comparable.

use crate::error::{EngineError, Result};
use regex::Regex;
use serde::{Deserialize, Serialize};
use std::sync::OnceLock;

/// A single timed caption cue. Field names match the Python CLI's `cues_json`.
#[derive(Clone, Debug, Serialize, Deserialize, PartialEq)]
pub struct Cue {
    pub start: f64,
    pub end: f64,
    pub text: String,
}

/// Collapse all whitespace runs to single spaces, as the CLI does.
pub fn normalize(text: &str) -> String {
    text.split_whitespace().collect::<Vec<_>>().join(" ")
}

fn vtt_time() -> &'static str {
    r"(?:\d{2,}:)?\d{2}:\d{2}\.\d{3}"
}

fn vtt_tag() -> &'static Regex {
    static TAG: OnceLock<Regex> = OnceLock::new();
    TAG.get_or_init(|| {
        Regex::new(&format!(
            r"</?(?:b|i|u|ruby|rt)>|</?c(?:\.[^>\s]+)*>|<v(?:\s+[^>]*)?>|</v>|<lang(?:\s+[^>]*)?>|</lang>|<{}>",
            vtt_time()
        ))
        .expect("vtt tag regex")
    })
}

fn vtt_timing() -> &'static Regex {
    static TIMING: OnceLock<Regex> = OnceLock::new();
    TIMING.get_or_init(|| {
        Regex::new(&format!(r"^({})\s+-->\s+({})", vtt_time(), vtt_time()))
            .expect("vtt timing regex")
    })
}

fn vtt_inline_time() -> &'static Regex {
    static INLINE: OnceLock<Regex> = OnceLock::new();
    INLINE.get_or_init(|| Regex::new(&format!(r"<{}>", vtt_time())).expect("vtt inline time regex"))
}

fn srt_clock() -> &'static Regex {
    static CLOCK: OnceLock<Regex> = OnceLock::new();
    CLOCK.get_or_init(|| Regex::new(r"\d{2}:\d{2}:\d{2}[,.]\d{3}").expect("srt clock regex"))
}

fn srt_timing() -> &'static Regex {
    static TIMING: OnceLock<Regex> = OnceLock::new();
    TIMING.get_or_init(|| {
        Regex::new(&format!(
            r"^({})\s+-->\s+({})",
            srt_clock().as_str(),
            srt_clock().as_str()
        ))
        .expect("srt timing regex")
    })
}

fn srt_markup() -> &'static Regex {
    static MARKUP: OnceLock<Regex> = OnceLock::new();
    MARKUP.get_or_init(|| Regex::new(r"</?(?:b|i|u)>").expect("srt markup regex"))
}

fn block_splitter() -> &'static Regex {
    static BLOCKS: OnceLock<Regex> = OnceLock::new();
    BLOCKS.get_or_init(|| Regex::new(r"\n[ \t]*\n").expect("block regex"))
}

/// Decode the HTML entities YouTube emits inside captions. Python's
/// `html.unescape` is broader; this covers named, decimal, and hex forms.
pub fn unescape_html(text: &str) -> String {
    if !text.contains('&') {
        return text.to_string();
    }
    let mut out = String::with_capacity(text.len());
    let bytes = text.as_bytes();
    let mut index = 0;
    while index < bytes.len() {
        if bytes[index] != b'&' {
            let start = index;
            while index < bytes.len() && bytes[index] != b'&' {
                index += 1;
            }
            out.push_str(&text[start..index]);
            continue;
        }
        // Look for a terminator close enough to be an entity, not a stray "&".
        let limit = (index + 12).min(bytes.len());
        let mut end = None;
        for probe in index + 1..limit {
            if bytes[probe] == b';' {
                end = Some(probe);
                break;
            }
            if !bytes[probe].is_ascii_alphanumeric() && bytes[probe] != b'#' {
                break;
            }
        }
        let Some(end) = end else {
            out.push('&');
            index += 1;
            continue;
        };
        let body = &text[index + 1..end];
        let decoded = match body {
            "amp" => Some('&'),
            "lt" => Some('<'),
            "gt" => Some('>'),
            "quot" => Some('"'),
            "apos" => Some('\''),
            "nbsp" => Some('\u{a0}'),
            "hellip" => Some('\u{2026}'),
            "mdash" => Some('\u{2014}'),
            "ndash" => Some('\u{2013}'),
            "rsquo" => Some('\u{2019}'),
            "lsquo" => Some('\u{2018}'),
            "ldquo" => Some('\u{201c}'),
            "rdquo" => Some('\u{201d}'),
            _ => {
                let digits = body.strip_prefix('#').map(|rest| {
                    if let Some(hex) = rest.strip_prefix('x').or_else(|| rest.strip_prefix('X')) {
                        u32::from_str_radix(hex, 16).ok()
                    } else {
                        rest.parse::<u32>().ok()
                    }
                });
                digits.flatten().and_then(char::from_u32)
            }
        };
        match decoded {
            Some(character) => {
                out.push(character);
                index = end + 1;
            }
            None => {
                out.push('&');
                index += 1;
            }
        }
    }
    out
}

/// Parse `H:MM:SS`, `MM:SS`, or a plain seconds value.
pub fn parse_seconds(value: &str) -> Option<f64> {
    let parts: Vec<&str> = value.split(':').collect();
    if parts.is_empty() || parts.len() > 3 {
        return None;
    }
    let mut numbers = Vec::with_capacity(parts.len());
    for part in &parts {
        let number: f64 = part.parse().ok()?;
        if !number.is_finite() || number < 0.0 {
            return None;
        }
        numbers.push(number);
    }
    if numbers.iter().skip(1).any(|number| *number >= 60.0) {
        return None;
    }
    let mut total = 0.0;
    for number in numbers {
        total = total * 60.0 + number;
    }
    Some(total)
}

/// Format seconds the way the CLI prints timestamps: `M:SS` or `H:MM:SS`.
pub fn timestamp(seconds: f64) -> String {
    let total = if seconds.is_finite() && seconds > 0.0 {
        seconds as i64
    } else {
        0
    };
    let hours = total / 3600;
    let remainder = total % 3600;
    let minutes = remainder / 60;
    let secs = remainder % 60;
    if hours > 0 {
        format!("{}:{:02}:{:02}", hours, minutes, secs)
    } else {
        format!("{}:{:02}", minutes, secs)
    }
}

fn validate(cues: Vec<Cue>) -> Result<Vec<Cue>> {
    for cue in &cues {
        if !cue.start.is_finite() || !cue.end.is_finite() || cue.start < 0.0 || cue.end < cue.start
        {
            return Err(EngineError::new(
                "invalid_captions",
                "Invalid caption timing.",
            ));
        }
    }
    // Preserve repetitions. Prefer occasional display overlap to lost speech.
    let mut sorted = cues;
    sorted.sort_by(|a, b| {
        a.start
            .partial_cmp(&b.start)
            .unwrap_or(std::cmp::Ordering::Equal)
    });
    Ok(sorted)
}

/// JSON3 is the structured caption format yt-dlp prefers. Its text is plain
/// text, so angle brackets are data, not markup.
pub fn parse_json3(raw: &str) -> Result<Vec<Cue>> {
    let data: serde_json::Value = serde_json::from_str(raw)
        .map_err(|_| EngineError::new("invalid_captions", "Malformed JSON3 captions."))?;
    let events = data
        .get("events")
        .and_then(|value| value.as_array())
        .ok_or_else(|| EngineError::new("invalid_captions", "Malformed JSON3 event list."))?;
    let mut cues = Vec::new();
    for event in events {
        // YouTube emits timing-only events (window/style changes) without
        // `segs`. Like the Python CLI, treat a missing list as empty; only a
        // present but malformed one is an error.
        let segments = match event.get("segs") {
            None | Some(serde_json::Value::Null) => continue,
            Some(value) => value
                .as_array()
                .ok_or_else(|| EngineError::new("invalid_captions", "Malformed JSON3 cue."))?,
        };
        let mut text = String::new();
        for segment in segments {
            let piece = match segment.get("utf8") {
                None => "",
                Some(value) => value
                    .as_str()
                    .ok_or_else(|| EngineError::new("invalid_captions", "Malformed JSON3 text."))?,
            };
            text.push_str(piece);
        }
        let text = normalize(&text);
        if text.is_empty() {
            continue;
        }
        let start = json3_millis(event, "tStartMs")? / 1000.0;
        let duration = json3_millis(event, "dDurationMs")? / 1000.0;
        cues.push(Cue {
            start,
            end: start + duration,
            text,
        });
    }
    validate(cues)
}

pub fn parse_vtt(raw: &str) -> Result<Vec<Cue>> {
    let text = raw.trim_start_matches('\u{feff}').replace("\r\n", "\n");
    let mut cues: Vec<Cue> = Vec::new();
    let mut previous_lines: Vec<String> = Vec::new();
    let mut previous_end = -1.0_f64;
    for block in block_splitter().split(&text) {
        let lines: Vec<&str> = block.split('\n').collect();
        match lines.first() {
            Some(first)
                if first.starts_with("NOTE")
                    || first.starts_with("STYLE")
                    || first.starts_with("REGION")
                    || first.starts_with("WEBVTT") =>
            {
                continue
            }
            None => continue,
            _ => {}
        }
        let Some(timing_index) = lines.iter().position(|line| line.contains("-->")) else {
            continue;
        };
        let Some(captures) = vtt_timing().captures(lines[timing_index]) else {
            return Err(EngineError::new(
                "invalid_captions",
                "Malformed VTT timestamp.",
            ));
        };
        let start = parse_seconds(&captures[1])
            .ok_or_else(|| EngineError::new("invalid_captions", "Malformed VTT timestamp."))?;
        let end = parse_seconds(&captures[2])
            .ok_or_else(|| EngineError::new("invalid_captions", "Malformed VTT timestamp."))?;
        let payload = &lines[timing_index + 1..];
        // Only de-roll cues with explicit YouTube rolling-caption evidence.
        let rolling = lines[timing_index].contains("position:")
            && payload.iter().any(|line| vtt_inline_time().is_match(line));
        let mut clean: Vec<String> = payload
            .iter()
            .map(|line| normalize(&unescape_html(&vtt_tag().replace_all(line, ""))))
            .filter(|line| !line.is_empty())
            .collect();
        let original = clean.clone();
        if rolling && start <= previous_end + 0.05 {
            let ceiling = previous_lines.len().min(clean.len());
            for size in (1..=ceiling).rev() {
                if previous_lines[previous_lines.len() - size..] == clean[..size] {
                    clean = clean[size..].to_vec();
                    break;
                }
            }
        }
        let text = normalize(&clean.join(" "));
        if !text.is_empty() {
            cues.push(Cue { start, end, text });
        }
        previous_lines = original;
        previous_end = end;
    }
    validate(cues)
}

fn parse_srt_time(value: &str) -> Result<f64> {
    let parts: Vec<&str> = value.trim().split([':', ',', '.']).collect();
    if parts.len() != 4
        || parts
            .iter()
            .any(|part| part.is_empty() || !part.chars().all(|c| c.is_ascii_digit()))
    {
        return Err(EngineError::new(
            "invalid_captions",
            "Malformed SRT timestamp.",
        ));
    }
    let numbers: Vec<u64> = parts.iter().map(|part| part.parse().unwrap_or(0)).collect();
    if numbers[1] >= 60 || numbers[2] >= 60 {
        return Err(EngineError::new(
            "invalid_captions",
            "Malformed SRT timestamp.",
        ));
    }
    Ok(numbers[0] as f64 * 3600.0
        + numbers[1] as f64 * 60.0
        + numbers[2] as f64
        + numbers[3] as f64 / 1000.0)
}

pub fn parse_srt(raw: &str) -> Result<Vec<Cue>> {
    let text = raw.trim_start_matches('\u{feff}').replace("\r\n", "\n");
    let mut cues = Vec::new();
    for block in block_splitter().split(&text) {
        let mut lines: Vec<&str> = block
            .split('\n')
            .filter(|line| !line.trim().is_empty())
            .collect();
        if lines.is_empty() {
            continue;
        }
        if lines[0].chars().all(|c| c.is_ascii_digit()) && !lines[0].is_empty() {
            lines.remove(0);
        }
        let Some(first) = lines.first() else { continue };
        let Some(captures) = srt_timing().captures(first) else {
            return Err(EngineError::new(
                "invalid_captions",
                "Malformed SRT timestamp.",
            ));
        };
        let start = parse_srt_time(&captures[1])?;
        let end = parse_srt_time(&captures[2])?;
        let body = normalize(
            &lines[1..]
                .iter()
                .map(|line| normalize(&unescape_html(&srt_markup().replace_all(line, ""))))
                .collect::<Vec<_>>()
                .join(" "),
        );
        if !body.is_empty() {
            cues.push(Cue {
                start,
                end,
                text: body,
            });
        }
    }
    validate(cues)
}

/// Group cues into the ≤480-character passages the CLI indexes and cites.
pub fn passages(cues: &[Cue]) -> Vec<Cue> {
    let mut result: Vec<Cue> = Vec::new();
    let mut current: Option<Cue> = None;
    for cue in cues {
        if let Some(active) = &current {
            let too_long = active.text.chars().count() + cue.text.chars().count() > 480;
            let too_old = cue.start - active.start >= 30.0;
            let gap = cue.start - active.end > 3.0;
            if too_long || too_old || gap {
                result.push(active.clone());
                current = None;
            }
        }
        match &mut current {
            None => current = Some(cue.clone()),
            Some(active) => {
                active.end = active.end.max(cue.end);
                active.text.push(' ');
                active.text.push_str(&cue.text);
            }
        }
    }
    if let Some(active) = current {
        result.push(active);
    }
    result
}

/// Cues whose envelope overlaps `[start, end)`. Zero-duration cues count at
/// their start, matching the CLI's `window`.
pub fn window(cues: &[Cue], start: f64, end: Option<f64>) -> Vec<Cue> {
    cues.iter()
        .filter(|cue| {
            (cue.end > start || cue.start >= start) && end.map_or(true, |end| cue.start < end)
        })
        .cloned()
        .collect()
}

/// The CLI's `[M:SS] text` transcript block format.
pub fn transcript(cues: &[Cue]) -> String {
    passages(cues)
        .iter()
        .map(|cue| format!("[{}] {}", timestamp(cue.start), cue.text))
        .collect::<Vec<_>>()
        .join("\n\n")
}

/// A JSON3 timing field: absent means 0 (the format omits zero values), but
/// a present value that isn't a number is malformed, not 0:00.
fn json3_millis(event: &serde_json::Value, key: &str) -> Result<f64> {
    match event.get(key) {
        None | Some(serde_json::Value::Null) => Ok(0.0),
        Some(value) => value.as_f64().ok_or_else(|| {
            EngineError::new(
                "invalid_captions",
                format!("Malformed JSON3 timestamp in {}.", key),
            )
        }),
    }
}

/// Detect and parse a caption file, mirroring `ytmd import`'s detection order.
pub fn parse_caption_file(raw: &str, suffix: &str) -> Result<(Vec<Cue>, String)> {
    // A UTF-8 BOM is common in exported files; extensions arrive with or
    // without the leading dot.
    let trimmed = raw.trim_start_matches('\u{feff}').trim_start();
    let lower = format!(".{}", suffix.trim_start_matches('.').to_ascii_lowercase());
    if lower == ".json3" || lower == ".json" || trimmed.starts_with('{') {
        return Ok((parse_json3(raw)?, "json3".to_string()));
    }
    if lower == ".srt" {
        return Ok((parse_srt(raw)?, "srt".to_string()));
    }
    if lower == ".vtt" || lower == ".webvtt" || trimmed.starts_with("WEBVTT") {
        return Ok((parse_vtt(raw)?, "vtt".to_string()));
    }
    if Regex::new(&format!(r"{}\s+-->", srt_clock().as_str()))
        .expect("srt probe regex")
        .is_match(raw)
    {
        return Ok((parse_srt(raw)?, "srt".to_string()));
    }
    Err(EngineError::new(
        "invalid_captions",
        "Import VTT, JSON3, or SRT caption files.",
    ))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn json3_parses_events_and_durations() {
        let raw = r#"{"events":[{"tStartMs":0,"dDurationMs":2000,"segs":[{"utf8":"Hello "},{"utf8":"world"}]},{"tStartMs":2000,"dDurationMs":1000,"segs":[{"utf8":"\n"}]}]}"#;
        let cues = parse_json3(raw).expect("json3");
        assert_eq!(cues.len(), 1);
        assert_eq!(cues[0].text, "Hello world");
        assert_eq!(cues[0].end, 2.0);
    }

    #[test]
    fn json3_skips_timing_only_events() {
        // YouTube's auto captions open with window/style events that carry no segs.
        let raw = r#"{"events":[{"tStartMs":0,"dDurationMs":9000,"id":1,"wpWinPosId":1},{"tStartMs":100,"dDurationMs":900,"segs":[{"utf8":"Hi"},{"tOffsetMs":40}]}]}"#;
        let cues = parse_json3(raw).expect("json3");
        assert_eq!(cues.len(), 1);
        assert_eq!(cues[0].text, "Hi");
        assert!(parse_json3(r#"{"events":[{"segs":"bad"}]}"#).is_err());
    }

    #[test]
    fn vtt_strips_tags_and_de_rolls() {
        let raw = "WEBVTT\n\n00:00:01.000 --> 00:00:03.000 position:10%\n<00:00:01.000>Hello there\n\n00:00:03.000 --> 00:00:05.000 position:10%\n<00:00:03.000>Hello there\ngeneral kenobi\n";
        let cues = parse_vtt(raw).expect("vtt");
        assert_eq!(cues.len(), 2);
        assert_eq!(cues[0].text, "Hello there");
        assert_eq!(cues[1].text, "general kenobi");
    }

    #[test]
    fn srt_parses_and_unescapes() {
        let raw = "1\n00:00:01,000 --> 00:00:02,500\n<b>Tom &amp; Jerry</b>\n\n2\n00:00:02,500 --> 00:00:04,000\nfine\n";
        let cues = parse_srt(raw).expect("srt");
        assert_eq!(cues.len(), 2);
        assert_eq!(cues[0].text, "Tom & Jerry");
    }

    #[test]
    fn passages_group_by_length_gap_and_span() {
        let cues = vec![
            Cue {
                start: 0.0,
                end: 1.0,
                text: "a".repeat(300),
            },
            Cue {
                start: 1.0,
                end: 2.0,
                text: "b".repeat(300),
            },
            Cue {
                start: 40.0,
                end: 41.0,
                text: "late".to_string(),
            },
        ];
        let grouped = passages(&cues);
        assert_eq!(grouped.len(), 3);
    }

    #[test]
    fn timestamps_match_cli_format() {
        assert_eq!(timestamp(0.0), "0:00");
        assert_eq!(timestamp(75.9), "1:15");
        assert_eq!(timestamp(3675.0), "1:01:15");
    }

    #[test]
    fn caption_file_detection_prefers_json_content() {
        let (cues, format) = parse_caption_file(
            r#"{"events":[{"tStartMs":0,"dDurationMs":1000,"segs":[{"utf8":"hi"}]}]}"#,
            ".txt",
        )
        .expect("detect");
        assert_eq!(format, "json3");
        assert_eq!(cues.len(), 1);
    }

    #[test]
    fn bom_prefixed_vtt_is_detected_from_content_and_extension() {
        let raw = "\u{feff}WEBVTT\n\n00:00:01.000 --> 00:00:02.000\nHello there\n";
        let (cues, format) = parse_caption_file(raw, "").expect("BOM vtt by content");
        assert_eq!(format, "vtt");
        assert_eq!(cues.len(), 1);
        let (_, format) = parse_caption_file(raw, "vtt").expect("extension without a dot");
        assert_eq!(format, "vtt");
        let (_, format) =
            parse_caption_file("1\n00:00:01,000 --> 00:00:02,000\nHi\n", "SRT").expect("srt ext");
        assert_eq!(format, "srt");
    }

    #[test]
    fn json3_rejects_present_but_non_numeric_timing() {
        let raw =
            r#"{"events":[{"tStartMs":"90000","dDurationMs":1000,"segs":[{"utf8":"hello"}]}]}"#;
        assert!(
            parse_json3(raw).is_err(),
            "a string start time must not become 0:00"
        );
        let ok = r#"{"events":[{"tStartMs":1000,"segs":[{"utf8":"hello"}]}]}"#;
        assert!(
            parse_json3(ok).is_ok(),
            "an omitted duration is still allowed"
        );
    }
}
