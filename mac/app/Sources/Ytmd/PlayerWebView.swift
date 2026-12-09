import SwiftUI
import WebKit

/// The YouTube IFrame player in a `WKWebView`. The page is a small local HTML
/// string; the player reports its time and state back through a script
/// message handler, and Swift drives it with `evaluateJavaScript`.
struct PlayerWebView: NSViewRepresentable {
    enum Event {
        case ready
        case time(Double, playing: Bool)
        case failed
        /// The command ran; the app can forget it.
        case applied(UUID)
    }

    let videoID: String
    /// Read once, when the page loads, so playhead updates don't re-render the host.
    let start: () -> Double
    let command: PlayerCommand?
    let onEvent: (Event) -> Void

    /// The page's origin. It must be a real https origin: YouTube refuses to
    /// play embeds that arrive with no referrer.
    static let origin = "https://com.geetkhosla.ytmd"
    private static let handler = "ytmd"

    /// Lets the Space shortcut know the player has focus and handles keys itself.
    final class WebView: WKWebView {}

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> WebView {
        let configuration = WKWebViewConfiguration()
        configuration.mediaTypesRequiringUserActionForPlayback = []
        configuration.userContentController.add(WeakMessageHandler(context.coordinator), name: Self.handler)
        let view = WebView(frame: .zero, configuration: configuration)
        view.navigationDelegate = context.coordinator
        view.setValue(false, forKey: "drawsBackground")
        view.setAccessibilityLabel("Video player")
        context.coordinator.webView = view
        context.coordinator.onEvent = onEvent
        context.coordinator.apply(command)
        view.loadHTMLString(Self.page(videoID: videoID, start: start()), baseURL: URL(string: Self.origin))
        return view
    }

    func updateNSView(_ view: WebView, context: Context) {
        context.coordinator.onEvent = onEvent
        context.coordinator.apply(command)
    }

    static func dismantleNSView(_ view: WebView, coordinator: Coordinator) {
        view.configuration.userContentController.removeScriptMessageHandler(forName: handler)
        view.loadHTMLString("", baseURL: nil)
    }

    final class Coordinator: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
        weak var webView: WKWebView?
        var onEvent: (Event) -> Void = { _ in }
        var lastCommand: UUID?
        private var pending: PlayerCommand?
        private var isReady = false

        func apply(_ command: PlayerCommand?) {
            guard let command, command.id != lastCommand else { return }
            lastCommand = command.id
            guard isReady else { pending = command; return }
            run(command)
        }

        private func run(_ command: PlayerCommand) {
            let script: String
            switch command.action {
            case let .seek(seconds, play):
                script = "ytmdSeek(\(max(0, seconds)), \(play))"
            case .toggle:
                script = "ytmdToggle()"
            }
            // Acknowledged only once the page ran it; a failed seek (during a
            // reload, say) is kept and retried when the player is ready again.
            let onEvent = self.onEvent
            webView?.evaluateJavaScript(script) { [weak self] _, error in
                if error == nil {
                    // Reported after the current SwiftUI update, never during it.
                    DispatchQueue.main.async { onEvent(.applied(command.id)) }
                } else {
                    self?.pending = command
                    self?.isReady = false
                }
            }
        }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            // Only the app's own page may talk to the app, not YouTube's iframe.
            guard message.frameInfo.isMainFrame,
                  message.frameInfo.securityOrigin.host == URL(string: PlayerWebView.origin)?.host,
                  let body = message.body as? [String: Any], let kind = body["event"] as? String else { return }
            switch kind {
            case "ready":
                isReady = true
                onEvent(.ready)
                if let pending { self.pending = nil; run(pending) }
            case "time":
                guard let seconds = body["t"] as? Double, seconds.isFinite, (0...10_000_000).contains(seconds) else { return }
                onEvent(.time(seconds, playing: body["playing"] as? Bool ?? false))
            case "error":
                onEvent(.failed)
            default:
                break
            }
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            onEvent(.failed)
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            onEvent(.failed)
        }

        /// The page loads only itself and YouTube's player. Links inside the
        /// player ("Watch on YouTube") open in the browser, web links only.
        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            guard let url = action.request.url else { return decisionHandler(.cancel) }
            if action.navigationType == .linkActivated || action.targetFrame == nil {
                if ["http", "https"].contains(url.scheme?.lowercased() ?? "") { NSWorkspace.shared.open(url) }
                return decisionHandler(.cancel)
            }
            let isMain = action.targetFrame?.isMainFrame ?? false
            if isMain {
                // Only the initial local page; no redirects of the main frame.
                let own = url.host == URL(string: PlayerWebView.origin)?.host || url.scheme == "about"
                return decisionHandler(own ? .allow : .cancel)
            }
            decisionHandler(Self.isAllowedPlayerHost(url) ? .allow : .cancel)
        }

        static func isAllowedPlayerHost(_ url: URL) -> Bool {
            guard url.scheme == "https" || url.scheme == "about", let host = url.host?.lowercased() else { return url.scheme == "about" }
            let allowed = ["youtube.com", "youtube-nocookie.com", "google.com", "ytimg.com", "googlevideo.com", "gstatic.com", "doubleclick.net"]
            return allowed.contains { host == $0 || host.hasSuffix("." + $0) }
        }
    }

    /// `WKUserContentController` retains its handlers; this breaks the cycle.
    private final class WeakMessageHandler: NSObject, WKScriptMessageHandler {
        weak var target: WKScriptMessageHandler?
        init(_ target: WKScriptMessageHandler) { self.target = target }
        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            target?.userContentController(controller, didReceive: message)
        }
    }

    static func page(videoID: String, start: Double) -> String {
        """
        <!doctype html>
        <html><head><meta charset="utf-8">
        <meta name="referrer" content="strict-origin-when-cross-origin">
        <style>html,body{margin:0;height:100%;background:#000;overflow:hidden}#player{width:100%;height:100%}</style>
        </head><body><div id="player"></div>
        <script>
        function post(m){window.webkit.messageHandlers.\(handler).postMessage(m)}
        var player, ready=false;
        function onYouTubeIframeAPIReady(){
          player=new YT.Player('player',{
            host:'https://www.youtube-nocookie.com', videoId:'\(videoID)',
            playerVars:{enablejsapi:1, origin:'\(origin)', playsinline:1, rel:0, start:\(Int(start))},
            events:{
              onReady:function(){ready=true;post({event:'ready'})},
              onError:function(e){post({event:'error',code:e.data})}
            }
          });
          setInterval(function(){
            if(!ready)return;
            post({event:'time',t:player.getCurrentTime()||0,playing:player.getPlayerState()===1});
          },\(Theme.Player.reportInterval));
        }
        function ytmdSeek(t,play){if(!ready)return;player.seekTo(t,true);if(play)player.playVideo()}
        function ytmdToggle(){if(!ready)return;player.getPlayerState()===1?player.pauseVideo():player.playVideo()}
        </script>
        <script src="https://www.youtube.com/iframe_api" onerror="post({event:'error',code:'offline'})"></script>
        </body></html>
        """
    }
}
