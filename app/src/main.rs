//! ytmd on GPUI. Reads the library and briefs straight from the Rust engine:
//! no JSON boundary, so a renamed field breaks the build, not the app.
//! One codebase for macOS, iOS and the web.

#![cfg_attr(target_family = "wasm", no_main)]

use gpui::{
    div, prelude::*, px, rgb, size, App, Bounds, Context, QuitMode, SharedString, TaskExt, Window,
    WindowBounds, WindowOptions,
};
#[cfg(not(target_family = "wasm"))]
use gpui_platform::application;

#[cfg(target_os = "macos")]
mod player;
mod source;

use source::Video;
use ytmd_core::brief::{Brief, Verdict};
use ytmd_core::captions::timestamp;

const PAPER: u32 = 0xf7f5f0;
const CARD: u32 = 0xfffdf9;
const INK: u32 = 0x1c1b19;
const MUTED: u32 = 0x57534e;
const LINE: u32 = 0xe4e1da;
const GREEN: u32 = 0x2d5038;
const TINT: u32 = 0xe6ede7;
const AMBER: u32 = 0x8a5a12;

struct Ytmd {
    label: String,
    videos: Vec<Video>,
    selected: Option<usize>,
    /// On a narrow screen the list and the brief take turns; this says which shows.
    showing_brief: bool,
    error: Option<SharedString>,
    #[cfg(target_os = "macos")]
    player: Option<player::Player>,
}

impl Ytmd {
    fn load() -> Self {
        let source::Loaded {
            videos,
            label,
            error,
        } = source::load();
        // YTMD_APP_SELECT=VIDEO_ID opens that video first (for screenshots and checks).
        let wanted = std::env::var("YTMD_APP_SELECT").ok();
        let showing_brief = wanted.is_some();
        let selected = wanted
            .and_then(|id| videos.iter().position(|video| video.id == id))
            .or((!videos.is_empty()).then_some(0));
        Self {
            label,
            videos,
            selected,
            showing_brief,
            error: error.map(Into::into),
            #[cfg(target_os = "macos")]
            player: None,
        }
    }

    /// The player for the selected video, made (or remade) on demand.
    #[cfg(target_os = "macos")]
    fn ensure_player(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        let Some(video) = self.selected.and_then(|index| self.videos.get(index)) else {
            self.player = None;
            return;
        };
        if self
            .player
            .as_ref()
            .is_some_and(|player| player.video_id == video.id)
        {
            return;
        }
        let start = video
            .brief
            .as_ref()
            .and_then(|brief| brief.start_at)
            .unwrap_or(0.0);
        self.player = match player::Player::new(&video.id, start, window, cx) {
            Ok(player) => Some(player),
            Err(error) => {
                self.error = Some(format!("The player could not open: {error}").into());
                None
            }
        };
    }

    /// Play from `seconds`: in the app's player where there is one (macOS),
    /// otherwise on YouTube at that moment.
    fn seek(&mut self, seconds: f64, cx: &mut App) {
        #[cfg(target_os = "macos")]
        if let Some(player) = &self.player {
            player.seek(seconds);
            return;
        }
        if let Some(video) = self.selected.and_then(|index| self.videos.get(index)) {
            cx.open_url(&ytmd_core::youtube::url_for(&video.id, Some(seconds)));
        }
    }
}

fn verdict_label(brief: &Brief) -> (String, u32) {
    match brief.verdict {
        Some(Verdict::Watch) => ("Watch".into(), GREEN),
        Some(Verdict::Skim) => (
            brief
                .start_at
                .map_or("Skim".into(), |at| format!("Skim from {}", timestamp(at))),
            AMBER,
        ),
        Some(Verdict::Skip) => ("Skip".into(), MUTED),
        None => ("Brief".into(), MUTED),
    }
}

impl Render for Ytmd {
    fn render(&mut self, window: &mut Window, cx: &mut Context<Self>) -> impl IntoElement {
        #[cfg(target_os = "macos")]
        self.ensure_player(window, cx);
        // Phones (and narrow windows) show one column at a time.
        let compact = window.viewport_size().width < px(720.0);
        let insets = window.insets().effective();
        let list = div()
            .id("videos")
            .when(compact, |list| list.w_full())
            .when(!compact, |list| {
                list.w(px(340.0))
                    .flex_none()
                    .border_r_1()
                    .border_color(rgb(LINE))
            })
            .h_full()
            .overflow_y_scroll()
            .child(
                div()
                    .px_4()
                    .pt_4()
                    .pb_2()
                    .text_xs()
                    .text_color(rgb(MUTED))
                    .child(self.label.clone()),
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
                        this.showing_brief = true;
                        cx.notify();
                    }))
                    .child(
                        div()
                            .text_sm()
                            .text_color(rgb(INK))
                            .line_clamp(2)
                            .child(video.title.clone()),
                    )
                    .child(
                        div()
                            .flex()
                            .gap_2()
                            .text_xs()
                            .text_color(rgb(MUTED))
                            .child(video.channel.clone())
                            .when_some(verdict, |row, (label, color)| {
                                row.child(div().text_color(rgb(color)).child(label))
                            }),
                    )
            }));

        let detail =
            match self.selected.and_then(|index| self.videos.get(index)) {
                Some(video) => {
                    #[cfg(target_os = "macos")]
                    let player = self.player.as_ref().map(|player| player.view.clone());
                    #[cfg(not(target_os = "macos"))]
                    let player: Option<gpui::AnyElement> = None;
                    div()
                        .w_full()
                        .min_w_0()
                        .flex()
                        .flex_col()
                        .when_some(player, |col, view| {
                            col.child(
                                div()
                                    .mx_8()
                                    .mt_8()
                                    .max_w(px(760.0))
                                    .h(px(428.0))
                                    .rounded_md()
                                    .overflow_hidden()
                                    .bg(gpui::black())
                                    .child(view),
                            )
                        })
                        .child(brief_view(video, compact, cx))
                        .into_any_element()
                }
                None => div()
                    .p_8()
                    .text_color(rgb(MUTED))
                    .child(self.error.clone().unwrap_or_else(|| {
                        "No saved videos yet. Add one with: ytmd add URL".into()
                    }))
                    .into_any_element(),
            };

        let back = div()
            .id("back")
            .px_4()
            .py_3()
            .text_sm()
            .text_color(rgb(GREEN))
            .cursor_pointer()
            .on_click(cx.listener(|this, _, _, cx| {
                this.showing_brief = false;
                cx.notify();
            }))
            .child("‹ Library");
        let detail = div()
            .id("detail")
            .flex_1()
            .min_w_0()
            .h_full()
            .overflow_y_scroll()
            .when(compact, |pane| pane.child(back))
            .child(detail);

        div()
            .size_full()
            .flex()
            .bg(rgb(PAPER))
            .text_color(rgb(INK))
            .pt(insets.top)
            .pb(insets.bottom)
            .pl(insets.left)
            .pr(insets.right)
            .map(|root| match (compact, self.showing_brief) {
                (false, _) => root.child(list).child(detail),
                (true, false) => root.child(list),
                (true, true) => root.child(detail),
            })
    }
}

fn brief_view(video: &Video, compact: bool, cx: &mut Context<Ytmd>) -> impl IntoElement {
    let meta = format!(
        "{} · {}",
        video.channel,
        video.duration_s.map_or("unknown length".into(), timestamp)
    );
    let head = div()
        .flex()
        .flex_col()
        .gap_1()
        .child(div().text_2xl().child(video.title.clone()))
        .child(div().text_sm().text_color(rgb(MUTED)).child(meta));
    let Some(brief) = &video.brief else {
        return div()
            .when(compact, |pane| pane.px_4().pb_8())
            .when(!compact, |pane| pane.p_8())
            .w_full()
            .min_w_0()
            .max_w(px(760.0))
            .flex()
            .flex_col()
            .gap_4()
            .child(head)
            .child(div().text_color(rgb(MUTED)).child("No brief yet."));
    };
    let (label, color) = verdict_label(brief);
    div()
        .when(compact, |pane| pane.px_4().pb_8())
        .when(!compact, |pane| pane.p_8())
        .w_full()
        .min_w_0()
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
                .child(
                    div()
                        .px_2()
                        .py_0p5()
                        .rounded_sm()
                        .bg(rgb(CARD))
                        .border_1()
                        .border_color(rgb(LINE))
                        .text_sm()
                        .text_color(rgb(color))
                        .child(label),
                )
                .when_some(brief.gist.clone(), |row, gist| {
                    row.child(div().flex_1().min_w_0().text_color(rgb(INK)).child(gist))
                }),
        )
        .child(div().text_color(rgb(MUTED)).child(brief.summary.clone()))
        .child(div().text_xs().text_color(rgb(MUTED)).child(format!(
            "{} of {} quotes checked against the captions · written by {}",
            brief.verified_count(),
            brief.points.len(),
            brief.agent
        )))
        .children(brief.points.iter().enumerate().map(|(index, point)| {
            let seconds = point.seconds;
            div()
                .flex()
                .gap_4()
                .py_2()
                .border_t_1()
                .border_color(rgb(LINE))
                .child(
                    div()
                        .id(("moment", index))
                        .w(px(56.0))
                        .flex_none()
                        .text_sm()
                        .text_color(rgb(GREEN))
                        .cursor_pointer()
                        .hover(|time| time.underline())
                        .on_click(cx.listener(move |this, _, _, cx| this.seek(seconds, cx)))
                        .child(timestamp(point.seconds)),
                )
                .child(
                    div()
                        .flex_1()
                        .min_w_0()
                        .flex()
                        .flex_col()
                        .gap_1()
                        .child(div().text_sm().child(point.title.clone()))
                        .child(
                            div()
                                .text_sm()
                                .text_color(rgb(MUTED))
                                .child(point.detail.clone()),
                        )
                        .when(point.verified, |col| {
                            col.child(
                                div()
                                    .text_sm()
                                    .italic()
                                    .text_color(rgb(INK))
                                    .child(format!("“{}”", point.quote)),
                            )
                        }),
                )
        }))
}

fn run(app: gpui::Application) {
    app.with_quit_mode(QuitMode::LastWindowClosed)
        .run(|cx: &mut App| {
            #[cfg(target_family = "wasm")]
            load_web_fonts(cx);
            // iOS gives the app the whole screen; desktops get a sized window.
            let options = if cfg!(target_os = "ios") {
                WindowOptions::default()
            } else {
                let bounds = Bounds::centered(None, size(px(1200.0), px(800.0)), cx);
                WindowOptions {
                    window_bounds: Some(WindowBounds::Windowed(bounds)),
                    ..Default::default()
                }
            };
            cx.open_window(options, |_, cx| {
                cx.new(|cx: &mut Context<Ytmd>| {
                    // YTMD_APP_SEEK=SECONDS seeks the player once it has loaded, through
                    // the same path a click on a moment takes (for checks without a mouse).
                    if let Some(seconds) = std::env::var("YTMD_APP_SEEK")
                        .ok()
                        .and_then(|value| value.parse::<f64>().ok())
                    {
                        cx.spawn(async move |this, cx| {
                            cx.background_executor()
                                .timer(std::time::Duration::from_secs(6))
                                .await;
                            this.update(cx, |this: &mut Ytmd, cx| this.seek(seconds, cx))
                                .ok();
                        })
                        .detach();
                    }
                    Ytmd::load()
                })
            })
            .detach_and_log_err(cx);
            cx.activate(true);
        });
}

#[cfg(not(target_family = "wasm"))]
fn main() {
    run(application());
}

/// The browser has no system fonts GPUI can read. GPUI's web text system
/// falls back to IBM Plex Sans, so the web build carries it (SIL OFL 1.1).
#[cfg(target_family = "wasm")]
fn load_web_fonts(cx: &App) {
    use std::borrow::Cow;
    let fonts = vec![
        Cow::Borrowed(include_bytes!("../assets/fonts/IBMPlexSans-Regular.ttf").as_slice()),
        Cow::Borrowed(include_bytes!("../assets/fonts/IBMPlexSans-Italic.ttf").as_slice()),
        Cow::Borrowed(include_bytes!("../assets/fonts/IBMPlexSans-SemiBold.ttf").as_slice()),
    ];
    if let Err(error) = cx.text_system().add_fonts(fonts) {
        log::error!("could not load fonts: {error:#}");
    }
}

#[cfg(target_family = "wasm")]
#[wasm_bindgen::prelude::wasm_bindgen(start)]
pub fn start() {
    gpui_platform::web_init();
    // One thread: GitHub Pages can't send the headers shared memory needs.
    run(gpui_platform::single_threaded_web());
}
