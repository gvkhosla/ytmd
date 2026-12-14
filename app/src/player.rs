//! The YouTube IFrame player in a `WKWebView`, shown inside the GPUI window
//! through `NativeView`. Same page and origin as the SwiftUI app's
//! `PlayerWebView`, so YouTube treats both the same way.

use gpui::{App, NativeView, Window};
use objc2::{class, msg_send, rc::Retained, runtime::AnyObject, Encode, Encoding};
use std::ffi::CString;
use std::ptr::{self, NonNull};

#[link(name = "WebKit", kind = "framework")]
unsafe extern "C" {}

/// YouTube refuses embeds that arrive with no referrer, so the local page
/// needs a real https origin.
const ORIGIN: &str = "https://com.geetkhosla.ytmd";

#[repr(C)]
#[derive(Clone, Copy)]
struct CGPoint {
    x: f64,
    y: f64,
}

#[repr(C)]
#[derive(Clone, Copy)]
struct CGSize {
    width: f64,
    height: f64,
}

#[repr(C)]
#[derive(Clone, Copy)]
struct CGRect {
    origin: CGPoint,
    size: CGSize,
}

// SAFETY: the layouts match CoreGraphics' structs on 64-bit Apple platforms.
unsafe impl Encode for CGPoint {
    const ENCODING: Encoding = Encoding::Struct("CGPoint", &[f64::ENCODING, f64::ENCODING]);
}
unsafe impl Encode for CGSize {
    const ENCODING: Encoding = Encoding::Struct("CGSize", &[f64::ENCODING, f64::ENCODING]);
}
unsafe impl Encode for CGRect {
    const ENCODING: Encoding = Encoding::Struct("CGRect", &[CGPoint::ENCODING, CGSize::ENCODING]);
}

pub struct Player {
    pub view: NativeView,
    web_view: Retained<AnyObject>,
    pub video_id: String,
}

fn ns_string(text: &str) -> Retained<AnyObject> {
    let text = CString::new(text.replace('\0', "")).expect("no interior nul");
    // SAFETY: a valid nul-terminated UTF-8 string.
    unsafe { msg_send![class!(NSString), stringWithUTF8String: text.as_ptr()] }
}

fn page(video_id: &str, start: f64) -> String {
    format!(
        r#"<!doctype html><html><head><meta charset="utf-8">
<meta name="referrer" content="strict-origin-when-cross-origin">
<style>html,body{{margin:0;height:100%;background:#000;overflow:hidden}}#player{{width:100%;height:100%}}</style>
</head><body><div id="player"></div><script>
var player, ready=false, pending=null;
function onYouTubeIframeAPIReady(){{
  player=new YT.Player('player',{{host:'https://www.youtube-nocookie.com', videoId:'{video_id}',
    playerVars:{{enablejsapi:1, origin:'{ORIGIN}', playsinline:1, rel:0, start:{start}}},
    events:{{onReady:function(){{ready=true; if(pending){{ytmdSeek(pending[0],pending[1]); pending=null}}}}}}}});
}}
function ytmdSeek(t,play){{if(!ready){{pending=[t,play];return}} player.seekTo(t,true); if(play)player.playVideo()}}
</script><script src="https://www.youtube.com/iframe_api"></script></body></html>"#,
        start = start.max(0.0) as i64
    )
}

impl Player {
    /// A player for `video_id`, starting at `start` seconds.
    pub fn new(
        video_id: &str,
        start: f64,
        window: &mut Window,
        cx: &mut App,
    ) -> anyhow::Result<Self> {
        // Video IDs come from the library and are always 11 URL-safe characters,
        // which is what makes them safe to put in the page and in scripts.
        anyhow::ensure!(
            video_id.len() == 11
                && video_id
                    .bytes()
                    .all(|b| b.is_ascii_alphanumeric() || b == b'-' || b == b'_'),
            "not a video ID"
        );
        // SAFETY: WKWebView and friends are classes in the linked WebKit
        // framework, and windows are built on the main thread.
        let web_view: Retained<AnyObject> = unsafe {
            let configuration: Retained<AnyObject> = msg_send![class!(WKWebViewConfiguration), new];
            // Seeking from a moment starts playback without another click.
            let _: () =
                msg_send![&*configuration, setMediaTypesRequiringUserActionForPlayback: 0usize];
            let web_view: objc2::rc::Allocated<AnyObject> = msg_send![class!(WKWebView), alloc];
            let frame = CGRect {
                origin: CGPoint { x: 0.0, y: 0.0 },
                size: CGSize {
                    width: 0.0,
                    height: 0.0,
                },
            };
            let web_view: Retained<AnyObject> =
                msg_send![web_view, initWithFrame: frame, configuration: &*configuration];
            let no: Retained<AnyObject> = msg_send![class!(NSNumber), numberWithBool: false];
            let _: () =
                msg_send![&*web_view, setValue: &*no, forKey: &*ns_string("drawsBackground")];
            let base: Retained<AnyObject> =
                msg_send![class!(NSURL), URLWithString: &*ns_string(ORIGIN)];
            let _: *mut AnyObject = msg_send![&*web_view, loadHTMLString: &*ns_string(&page(video_id, start)), baseURL: &*base];
            web_view
        };
        // SAFETY: a live NSView that is not in any other view hierarchy.
        let view = unsafe { NativeView::new(NonNull::from(&*web_view).cast(), window, cx)? };
        view.set_background(gpui::black(), cx);
        Ok(Self {
            view,
            web_view,
            video_id: video_id.to_string(),
        })
    }

    /// Jump to `seconds` and play.
    pub fn seek(&self, seconds: f64) {
        let script = format!("ytmdSeek({}, true)", seconds.max(0.0));
        // SAFETY: the web view is live, and GPUI listeners run on the main thread.
        unsafe {
            let _: () = msg_send![&*self.web_view, evaluateJavaScript: &*ns_string(&script), completionHandler: ptr::null::<AnyObject>()];
        }
    }
}
