//! Where the app's videos come from. Native builds read the local library
//! through the engine; the web build has no file system or SQLite, so it shows
//! the published example library that the website is built from.

use ytmd_core::brief::Brief;

pub struct Video {
    pub id: String,
    pub title: String,
    pub channel: String,
    pub duration_s: Option<f64>,
    pub brief: Option<Brief>,
}

pub struct Loaded {
    pub videos: Vec<Video>,
    /// One line saying what is shown, e.g. "27 saved videos · ~/ytmd".
    pub label: String,
    pub error: Option<String>,
}

#[cfg(not(target_family = "wasm"))]
pub fn load() -> Loaded {
    use ytmd_core::brief;
    use ytmd_core::db::{self, Library};

    let library = Library::new(Library::default_dir());
    let result = (|| -> Result<Vec<Video>, String> {
        let Some(conn) = library.open_read().map_err(|error| error.message)? else {
            return Ok(Vec::new());
        };
        let summaries = db::list(&conn, None, 500, 0).map_err(|error| error.message)?;
        Ok(summaries
            .into_iter()
            .map(|summary| Video {
                brief: brief::load(&library.dir, &summary.id).ok().flatten(),
                id: summary.id,
                title: summary.title,
                channel: summary.channel,
                duration_s: summary.duration_s,
            })
            .collect())
    })();
    let (videos, error) = match result {
        Ok(videos) => (videos, None),
        Err(error) => (Vec::new(), Some(error)),
    };
    Loaded {
        label: format!("{} saved videos · {}", videos.len(), library.dir.display()),
        videos,
        error,
    }
}

/// The 30 briefs published on the website, compiled into the web build.
#[cfg(target_family = "wasm")]
pub fn load() -> Loaded {
    match published() {
        Ok(videos) => Loaded {
            label: format!("{} example briefs", videos.len()),
            videos,
            error: None,
        },
        Err(error) => Loaded {
            videos: Vec::new(),
            label: String::new(),
            error: Some(error.to_string()),
        },
    }
}

#[cfg_attr(not(target_family = "wasm"), allow(dead_code))]
fn published() -> Result<Vec<Video>, serde_json::Error> {
    use serde::Deserialize;
    use std::collections::HashMap;
    use ytmd_core::brief::Point;

    #[derive(Deserialize)]
    struct Curated {
        videos: Vec<CuratedVideo>,
    }
    #[derive(Deserialize)]
    struct CuratedVideo {
        id: String,
    }
    #[derive(Deserialize)]
    struct Briefs {
        videos: HashMap<String, Entry>,
    }
    #[derive(Deserialize)]
    struct Entry {
        title: String,
        channel: String,
        duration_s: Option<f64>,
        brief: serde_json::Map<String, serde_json::Value>,
        points: Vec<PublishedPoint>,
    }
    /// Published points are only the ones whose quote was found in the captions.
    #[derive(Deserialize)]
    struct PublishedPoint {
        seconds: f64,
        title: String,
        detail: String,
        quote: String,
    }

    let curated: Curated = serde_json::from_str(include_str!("../../examples/library.json"))?;
    let mut briefs: Briefs =
        serde_json::from_str(include_str!("../../examples/library-briefs.json"))?;
    let mut videos = Vec::new();
    for CuratedVideo { id } in curated.videos {
        let Some(entry) = briefs.videos.remove(&id) else {
            continue;
        };
        // The published brief is the app's brief without its ID and points.
        let mut fields = entry.brief;
        fields.insert("videoID".into(), id.clone().into());
        fields.insert("points".into(), serde_json::Value::Array(Vec::new()));
        let mut brief: Brief = serde_json::from_value(serde_json::Value::Object(fields))?;
        brief.points = entry
            .points
            .into_iter()
            .map(|point| Point {
                seconds: point.seconds,
                title: point.title,
                detail: point.detail,
                quote: point.quote,
                verified: true,
            })
            .collect();
        videos.push(Video {
            id,
            title: entry.title,
            channel: entry.channel,
            duration_s: entry.duration_s,
            brief: Some(brief),
        });
    }
    Ok(videos)
}

#[cfg(test)]
mod tests {
    #[test]
    fn the_published_library_reads_as_30_briefs() {
        let videos = super::published().expect("the website's library parses");
        assert_eq!(videos.len(), 30);
        assert!(videos.iter().all(|video| video.brief.is_some()));
        assert!(videos.iter().all(|video| video
            .brief
            .as_ref()
            .is_some_and(|brief| !brief.points.is_empty())));
    }
}
