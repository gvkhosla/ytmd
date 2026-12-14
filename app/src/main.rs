use gpui::{div, prelude::*, px, rgb, size, App, Bounds, Context, QuitMode, TaskExt, Window, WindowBounds, WindowOptions};
use gpui_platform::application;

struct Hello;

impl Render for Hello {
    fn render(&mut self, _window: &mut Window, _cx: &mut Context<Self>) -> impl IntoElement {
        div().size_full().flex().items_center().justify_center().bg(rgb(0xf7f5f0)).text_color(rgb(0x1c1b19)).child("ytmd")
    }
}

fn main() {
    application().with_quit_mode(QuitMode::LastWindowClosed).run(|cx: &mut App| {
        let bounds = Bounds::centered(None, size(px(900.0), px(600.0)), cx);
        cx.open_window(WindowOptions { window_bounds: Some(WindowBounds::Windowed(bounds)), ..Default::default() }, |_, cx| cx.new(|_| Hello))
            .detach_and_log_err(cx);
        cx.activate(true);
    });
}
