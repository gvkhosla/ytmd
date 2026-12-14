//! Chapter detection: publisher chapters from the player response, timestamped
//! description lines, and deterministic time sections when a video has neither.

use crate::captions::{normalize, parse_seconds, timestamp};
use regex::Regex;
use serde::{Deserialize, Serialize};
use std::collections::{BTreeSet, HashSet};
use std::sync::OnceLock;

pub const MAP_SECTION_SECONDS: f64 = 300.0;

#[derive(Clone, Debug, Serialize, Deserialize, PartialEq)]
pub struct Chapter {
    pub start: f64,
    pub title: String,
    pub end: Option<f64>,
}

/// A chapter with the citation URL the app links to.
#[derive(Clone, Debug, Serialize)]
pub struct PublicChapter {
    pub start: f64,
    pub title: String,
    pub end: Option<f64>,
    pub url: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub number: Option<usize>,
}

/// yt-dlp sometimes returns numbers as strings; `float()` accepts both.
fn json_number(value: &serde_json::Value) -> Option<f64> {
    match value {
        serde_json::Value::Number(number) => number.as_f64(),
        serde_json::Value::String(text) => text.trim().parse::<f64>().ok(),
        _ => None,
    }
}

fn chapter_line() -> &'static Regex {
    static LINE: OnceLock<Regex> = OnceLock::new();
    // The Python original uses a `(?!\d)` lookahead; the Rust regex crate has no
    // lookaround, so the same guard is applied to the match end offset below.
    LINE.get_or_init(|| {
        Regex::new(r"^\s*(?:[-*•]+\s+)?(?:\d{1,2}[.)]\s+)?\(?((?:\d{1,2}:)?\d{1,2}:\d{2})\)?\s*(?:[-–—:|]\s*)*(.*?)\s*$")
            .expect("chapter line regex")
    })
}

fn finish(items: Vec<(f64, String, Option<f64>)>, duration: Option<f64>) -> Vec<Chapter> {
    let mut cleaned: Vec<Chapter> = Vec::new();
    let mut seen: HashSet<u64> = HashSet::new();
    for (start, title, end) in items {
        if !start.is_finite() || start < 0.0 || !seen.insert(start.to_bits()) {
            continue;
        }
        if let Some(duration) = duration {
            if start > duration {
                continue;
            }
        }
        cleaned.push(Chapter { start, title, end });
    }
    cleaned.sort_by(|a, b| {
        a.start
            .partial_cmp(&b.start)
            .unwrap_or(std::cmp::Ordering::Equal)
    });
    let count = cleaned.len();
    for index in 0..count {
        let next = if index + 1 < count {
            Some(cleaned[index + 1].start)
        } else {
            duration
        };
        let current = cleaned[index].clone();
        let mut end = current.end;
        let needs_next =
            end.is_none() || (next.is_some() && end.unwrap_or(0.0) > next.unwrap_or(0.0));
        if needs_next {
            end = Some(next.unwrap_or(current.start));
        } else if end.unwrap_or(0.0) < current.start {
            end = Some(current.start);
        }
        cleaned[index].end = end;
    }
    cleaned
}

/// Timestamped lines in a description. Two or more make a chapter list; a
/// single timestamp is just prose.
pub fn parse_chapters(description: &str, duration: Option<f64>) -> Vec<Chapter> {
    if description.is_empty() {
        return Vec::new();
    }
    let mut best: Vec<(f64, String, Option<f64>)> = Vec::new();
    let mut run: Vec<(f64, String, Option<f64>)> = Vec::new();
    for line in description.split('\n') {
        let Some(captures) = chapter_line().captures(line) else {
            continue;
        };
        let whole = captures.get(1).expect("timestamp group");
        let after = line.as_bytes().get(whole.end());
        if after.map_or(false, |byte| byte.is_ascii_digit()) {
            continue;
        }
        let Some(start) = parse_seconds(&whole.as_str()) else {
            continue;
        };
        let title = normalize(captures.get(2).map_or("", |group| group.as_str()))
            .trim_matches(|c: char| " -–—:|".contains(c))
            .to_string();
        if title.is_empty()
            || title.eq_ignore_ascii_case("am")
            || title.eq_ignore_ascii_case("pm")
            || title.to_ascii_lowercase().starts_with("http://")
            || title.to_ascii_lowercase().starts_with("https://")
        {
            continue;
        }
        if let Some(last) = run.last() {
            if start < last.0 {
                if run.len() > best.len() {
                    best = std::mem::take(&mut run);
                }
                run.clear();
            }
        }
        run.push((start, title, None));
    }
    if run.len() > best.len() {
        best = run;
    }
    if best.len() >= 2 {
        finish(best, duration)
    } else {
        Vec::new()
    }
}

/// Prefer the player's chapter markers, then fall back to the description.
pub fn chapters_from_player(
    info: &serde_json::Value,
    description: &str,
    duration: Option<f64>,
) -> Vec<Chapter> {
    let mut items: Vec<(f64, String, Option<f64>)> = Vec::new();
    if let Some(raw) = info.get("chapters").and_then(|value| value.as_array()) {
        for entry in raw {
            // A malformed chapter list is discarded wholesale, never half-trusted.
            let Some(object) = entry.as_object() else {
                items.clear();
                break;
            };
            let title = normalize(
                object
                    .get("title")
                    .and_then(|value| value.as_str())
                    .unwrap_or(""),
            );
            let Some(start) = object.get("start_time").and_then(json_number) else {
                items.clear();
                break;
            };
            let mut end = object.get("end_time").and_then(json_number);
            if title.is_empty() || !start.is_finite() || start < 0.0 {
                continue;
            }
            if let Some(value) = end {
                if !value.is_finite() || value < start {
                    end = None;
                }
            }
            items.push((start, title, end));
        }
    }
    let result = if items.is_empty() {
        Vec::new()
    } else {
        finish(items, duration)
    };
    if result.is_empty() {
        parse_chapters(description, duration)
    } else {
        result
    }
}

/// Read stored chapters, falling back to the description for older libraries.
pub fn public_chapters(
    video_id: &str,
    chapters_json: Option<&str>,
    description: &str,
    duration: Option<f64>,
) -> Vec<PublicChapter> {
    let mut chapters: Vec<Chapter> = Vec::new();
    if let Some(raw) = chapters_json {
        if !raw.is_empty() {
            if let Ok(parsed) = serde_json::from_str::<Vec<Chapter>>(raw) {
                chapters = parsed;
            }
        }
    }
    if chapters.is_empty() {
        chapters = parse_chapters(description, duration);
    }
    chapters
        .into_iter()
        .map(|chapter| PublicChapter {
            url: crate::youtube::url_for(video_id, Some(chapter.start)),
            start: chapter.start,
            title: chapter.title,
            end: chapter.end,
            number: None,
        })
        .collect()
}

/// How many 5-minute sections a video of `duration` seconds has.
pub fn generated_section_count(duration: Option<f64>) -> usize {
    match duration {
        Some(duration) if duration.is_finite() && duration > 0.0 => {
            // Saturating: a nonsense duration (1e20 s) can't allocate anything.
            (duration / MAP_SECTION_SECONDS)
                .ceil()
                .min(usize::MAX as f64) as usize
        }
        _ => 0,
    }
}

/// One page of the deterministic 5-minute sections for videos without
/// publisher chapters. Only the requested page is built, whatever the length.
pub fn generated_time_sections_page(
    duration: Option<f64>,
    offset: usize,
    limit: usize,
) -> Vec<serde_json::Value> {
    let total = generated_section_count(duration);
    let Some(duration) = duration else {
        return Vec::new();
    };
    (offset.min(total)..offset.saturating_add(limit).min(total))
        .map(|index| {
            let start = index as f64 * MAP_SECTION_SECONDS;
            let end = (start + MAP_SECTION_SECONDS).min(duration);
            serde_json::json!({
                "number": index + 1,
                "title": format!("{}–{}", timestamp(start), timestamp(end)),
                "start": start,
                "end": end,
            })
        })
        .collect()
}

/// Every 5-minute section; for tests and short videos.
pub fn generated_time_sections(duration: Option<f64>) -> Vec<serde_json::Value> {
    generated_time_sections_page(duration, 0, generated_section_count(duration).min(10_000))
}

/// Divide a preview budget across sections, largest remainder last.
pub fn fair_string_shares(lengths: &[usize], budget: usize) -> Vec<usize> {
    let mut shares = vec![0usize; lengths.len()];
    if lengths.is_empty() || budget == 0 {
        return shares;
    }
    let mut remaining: BTreeSet<usize> = (0..lengths.len())
        .filter(|index| lengths[*index] > 0)
        .collect();
    let mut leftover = budget;
    while leftover > 0 && !remaining.is_empty() {
        let each = leftover / remaining.len();
        let extra = leftover % remaining.len();
        if each == 0 {
            for index in remaining.clone() {
                if leftover == 0 {
                    break;
                }
                let take = 1.min(lengths[index].saturating_sub(shares[index]));
                shares[index] += take;
                leftover -= take;
                if shares[index] >= lengths[index] {
                    remaining.remove(&index);
                }
            }
            continue;
        }
        let mut new_leftover = 0;
        for (position, index) in remaining.clone().into_iter().enumerate() {
            let grant = (each + if position < extra { 1 } else { 0 }).min(leftover);
            let take = grant.min(lengths[index].saturating_sub(shares[index]));
            shares[index] += take;
            leftover -= take;
            new_leftover += grant - take;
            if shares[index] >= lengths[index] {
                remaining.remove(&index);
            }
        }
        leftover = if new_leftover < leftover || !remaining.is_empty() {
            new_leftover
        } else {
            0
        };
    }
    shares
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn description_chapters_need_two_entries() {
        assert!(parse_chapters("0:00 Intro\n", None).is_empty());
        let chapters = parse_chapters("0:00 Intro\n1:30 The middle\n3:00 End\n", Some(200.0));
        assert_eq!(chapters.len(), 3);
        assert_eq!(chapters[1].title, "The middle");
        assert_eq!(chapters[0].end, Some(90.0));
        assert_eq!(chapters[2].end, Some(200.0));
    }

    #[test]
    fn player_chapters_win_over_description() {
        let info = serde_json::json!({
            "chapters": [
                {"title": "One", "start_time": 0.0, "end_time": 10.0},
                {"title": "Two", "start_time": 10.0, "end_time": 20.0}
            ]
        });
        let chapters = chapters_from_player(&info, "0:00 Description\n1:00 Wins?\n", Some(20.0));
        assert_eq!(chapters[0].title, "One");
        assert_eq!(chapters.len(), 2);
    }

    #[test]
    fn generated_sections_are_five_minutes() {
        let sections = generated_time_sections(Some(700.0));
        assert_eq!(sections.len(), 3);
        assert_eq!(sections[1]["start"], 300.0);
        assert_eq!(sections[2]["end"], 700.0);
    }

    #[test]
    fn shares_never_exceed_lengths() {
        let shares = fair_string_shares(&[10, 500, 40], 100);
        assert_eq!(shares.iter().sum::<usize>(), 100);
        assert!(shares[1] <= 500);
    }

    #[test]
    fn huge_durations_only_build_the_requested_page() {
        assert_eq!(generated_section_count(Some(1e20)) > 1_000_000, true);
        let page = generated_time_sections_page(Some(1e20), 3, 5);
        assert_eq!(page.len(), 5);
        assert_eq!(page[0]["number"], 4);
        assert_eq!(generated_time_sections_page(Some(700.0), 0, 50).len(), 3);
        assert!(generated_time_sections_page(Some(700.0), 10, 50).is_empty());
        assert!(generated_time_sections_page(Some(f64::NAN), 0, 50).is_empty());
    }
}
