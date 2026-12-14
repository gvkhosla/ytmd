//! ytmd on GPUI. Reads the library and briefs straight from the Rust engine:
//! no JSON boundary, so a renamed field breaks the build, not the app.

use gpui::{
    div, prelude::*, px, rgb, size, App, Bounds, Context, QuitMode, SharedString, TaskExt, Window,
    WindowBounds, WindowOptions,
};
use gpui_platform::application;
use ytmd_core::brief::{self, Brief, Verdict};
use ytmd_core::captions::timestamp;
use ytmd_core::db::{self, Library, VideoSummary};

const PAPER: u32 = 0xf7f5f0;
const CARD: u32 = 0xfffdf9;
const INK: u32 = 0x1c1b19;
const MUTED: u32 = 0x57534e;
const LINE: u32 = 0xe4e1da;
const GREEN: u32 = 0x2d5038;
const TINT: u32 = 0xe6ede7;
const AMBER: u32 = 0x8a5a12;

struct Video {
    summary: VideoSummary,
    brief: Option<Brief>,
}

struct Ytmd {
    library: Library,
    videos: Vec<Video>,
    selected: Option<usize>,
    error: Option<SharedString>,
}

impl Ytmd {
    fn load() -> Self {
        let library = Library::new(Library::default_dir());
        let (videos, error) = match load_videos(&library) {
            Ok(videos) => (videos, None),
            Err(error) => (Vec::new(), Some(error.into())),
        };
        // YTMD_APP_SELECT=VIDEO_ID opens that video first (for screenshots and checks).
        let wanted = std::env::var("YTMD_APP_SELECT").ok();
        let selected = wanted
            .and_then(|id| videos.iter().position(|video| video.summary.id == id))
            .or((!videos.is_empty()).then_some(0));
        Self { library, videos, selected, error }
    }
}

fn load_videos(library: &Library) -> Result<Vec<Video>, String> {
    let Some(conn) = library.open_read().map_err(|error| error.message)? else {
        return Ok(Vec::new());
    };
    let summaries = db::list(&conn, None, 500, 0).map_err(|error| error.message)?;
    Ok(summaries
        .into_iter()
        .map(|summary| {
            let brief = brief::load(&library.dir, &summary.id).ok().flatten();
            Video { summary, brief }
        })
        .collect())
}

fn verdict_label(brief: &Brief) -> (String, u32) {
    match brief.verdict {
        Some(Verdict::Watch) => ("Watch".into(), GREEN),
        Some(Verdict::Skim) => (
            brief.start_at.map_or("Skim".into(), |at| format!("Skim from {}", timestamp(at))),
            AMBER,
        ),
        Some(Verdict::Skip) => ("Skip".into(), MUTED),
        None => ("Brief".into(), MUTED),
    }
}

impl Render for Ytmd {
    fn render(&mut self, _window: &mut Window, cx: &mut Context<Self>) -> impl IntoElement {
        let list = div()
            .id("videos")
            .w(px(340.0))
            .h_full()
            .flex_none()
            .overflow_y_scroll()
            .border_r_1()
            .border_color(rgb(LINE))
            .child(
                div()
                    .px_4()
                    .pt_4()
                    .pb_2()
                    .text_xs()
                    .text_color(rgb(MUTED))
                    .child(format!("{} saved videos · {}", self.videos.len(), self.library.dir.display())),
            )
            .children(self.videos.iter().enumerate().map(|(index, video)| {
                let selected = self.selected == Some(index);
                let verdict = video.brief.as_ref().map(verdict_label);
                div()
                    .id(index)
                    .mx_2()
                    .px_3()
                    .py_2()
                    .rounded_md()
                    .cursor_pointer()
                    .when(selected, |row| row.bg(rgb(TINT)))
                    .hover(|row| row.bg(rgb(0xefece6)))
                    .on_click(cx.listener(move |this, _, _, cx| {
                        this.selected = Some(index);
                        cx.notify();
                    }))
                    .child(div().text_sm().text_color(rgb(INK)).line_clamp(2).child(video.summary.title.clone()))
                    .child(
                        div()
                            .flex()
                            .gap_2()
                            .text_xs()
                            .text_color(rgb(MUTED))
                            .child(video.summary.channel.clone())
                            .when_some(verdict, |row, (label, color)| row.child(div().text_color(rgb(color)).child(label))),
                    )
            }));

        let detail = match self.selected.and_then(|index| self.videos.get(index)) {
            Some(video) => brief_view(video).into_any_element(),
            None => div()
                .p_8()
                .text_color(rgb(MUTED))
                .child(self.error.clone().unwrap_or_else(|| "No saved videos yet. Add one with: ytmd add URL".into()))
                .into_any_element(),
        };

        div()
            .size_full()
            .flex()
            .bg(rgb(PAPER))
            .text_color(rgb(INK))
            .child(list)
            .child(div().id("detail").flex_1().h_full().overflow_y_scroll().child(detail))
    }
}

fn brief_view(video: &Video) -> impl IntoElement {
    let summary = &video.summary;
    let meta = format!(
        "{} · {}",
        summary.channel,
        summary.duration_s.map_or("unknown length".into(), timestamp)
    );
    let head = div()
        .flex()
        .flex_col()
        .gap_1()
        .child(div().text_2xl().child(summary.title.clone()))
        .child(div().text_sm().text_color(rgb(MUTED)).child(meta));
    let Some(brief) = &video.brief else {
        return div()
            .p_8()
            .max_w(px(760.0))
            .flex()
            .flex_col()
            .gap_4()
            .child(head)
            .child(div().text_color(rgb(MUTED)).child("No brief yet."));
    };
    let (label, color) = verdict_label(brief);
    div()
        .p_8()
        .max_w(px(760.0))
        .flex()
        .flex_col()
        .gap_4()
        .child(head)
        .child(
            div()
                .flex()
                .gap_3()
                .items_center()
                .child(div().px_2().py_0p5().rounded_sm().bg(rgb(CARD)).border_1().border_color(rgb(LINE)).text_sm().text_color(rgb(color)).child(label))
                .when_some(brief.gist.clone(), |row, gist| row.child(div().text_color(rgb(INK)).child(gist))),
        )
        .child(div().text_color(rgb(MUTED)).child(brief.summary.clone()))
        .child(
            div()
                .text_xs()
                .text_color(rgb(MUTED))
                .child(format!("{} of {} quotes checked against the captions · written by {}", brief.verified_count(), brief.points.len(), brief.agent)),
        )
        .children(brief.points.iter().map(|point| {
            div()
                .flex()
                .gap_4()
                .py_2()
                .border_t_1()
                .border_color(rgb(LINE))
                .child(div().w(px(56.0)).flex_none().text_sm().text_color(rgb(GREEN)).child(timestamp(point.seconds)))
                .child(
                    div()
                        .flex_1()
                        .min_w_0()
                        .flex()
                        .flex_col()
                        .gap_1()
                        .child(div().text_sm().child(point.title.clone()))
                        .child(div().text_sm().text_color(rgb(MUTED)).child(point.detail.clone()))
                        .when(point.verified, |col| {
                            col.child(div().text_sm().italic().text_color(rgb(INK)).child(format!("“{}”", point.quote)))
                        }),
                )
        }))
}

fn main() {
    application().with_quit_mode(QuitMode::LastWindowClosed).run(|cx: &mut App| {
        let bounds = Bounds::centered(None, size(px(1200.0), px(800.0)), cx);
        cx.open_window(
            WindowOptions { window_bounds: Some(WindowBounds::Windowed(bounds)), ..Default::default() },
            |_, cx| cx.new(|_| Ytmd::load()),
        )
        .detach_and_log_err(cx);
        cx.activate(true);
    });
}
