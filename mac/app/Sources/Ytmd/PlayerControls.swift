import AppKit
import SwiftUI

extension Theme {
    /// Layout and timing of the video page (DESIGN.md → Layout → Video page).
    enum Player {
        /// At or above this width the page splits into two columns.
        static let twoColumnWidth: CGFloat = 1000
        static let mainMinWidth: CGFloat = 520
        static let sidebarMinWidth: CGFloat = 300
        static let sidebarMaxWidth: CGFloat = 360
        /// Share of the page the sidebar takes before clamping.
        static let sidebarShare: CGFloat = 0.3
        /// Height of the following transcript when the page is stacked.
        static let stackedTranscriptHeight: CGFloat = 360
        /// After the reader scrolls the transcript, it stops following the playhead this long.
        static let followPause: TimeInterval = 4
        /// How often the embedded player reports its time, in milliseconds.
        static let reportInterval = 250
        static let aspectRatio: CGFloat = 16 / 9
        static let timeColumn: CGFloat = 56
        /// Most the Ask answers take in the right column before they scroll.
        static let askHistoryHeight: CGFloat = 320
    }
}

/// A request for the embedded player. Each one has its own identity so the
/// same seek can be repeated.
struct PlayerCommand: Equatable {
    enum Action: Equatable {
        case seek(Double, play: Bool)
        case toggle
    }

    let id = UUID()
    let action: Action
}

/// A timestamp that plays the in-app player from that second.
/// Option-click opens the moment on YouTube instead.
struct PlayerTimestamp: View {
    @Environment(AppState.self) private var state
    @Environment(\.openURL) private var openURL
    let seconds: Double
    let videoID: String
    var isCurrent = false

    @State private var hovering = false

    private var label: String { Format.timestamp(seconds) }

    var body: some View {
        Button {
            if NSEvent.modifierFlags.contains(.option) {
                if let url = Self.youtubeURL(videoID, at: seconds) { openURL(url) }
            } else {
                state.seek(to: seconds)
            }
        } label: {
            Text(label)
                .font(Theme.Fonts.time)
                .foregroundStyle(Theme.green)
                .padding(.horizontal, 5)
                .padding(.vertical, 1)
                .background(
                    Theme.green.opacity(hovering || isCurrent ? 0.14 : 0),
                    in: RoundedRectangle(cornerRadius: Theme.Metrics.citationRadius, style: .continuous)
                )
                .padding(.horizontal, -5)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help("Play from \(label). Option-click to open on YouTube.")
        .accessibilityLabel("Play from \(Format.spoken(seconds))")
        .accessibilityHint("Plays the video here. Option-click opens YouTube.")
    }

    static func youtubeURL(_ videoID: String, at seconds: Double) -> URL? {
        URL(string: "https://www.youtube.com/watch?v=\(videoID)&t=\(Int(seconds))s")
    }
}

extension View {
    /// Space plays and pauses the in-app player unless a text field (or the
    /// player itself, which handles Space) has keyboard focus.
    func spaceTogglesPlayback(_ toggle: @escaping () -> Void) -> some View {
        modifier(SpacePlaybackShortcut(toggle: toggle))
    }
}

extension View {
    /// Calls `action` when the reader scrolls (wheel or trackpad) over this view.
    func onScrollWheel(_ action: @escaping () -> Void) -> some View {
        modifier(ScrollWheelObserver(action: action))
    }
}

private struct ScrollWheelObserver: ViewModifier {
    let action: () -> Void
    @State private var hovering = false
    @State private var monitor: Any?

    func body(content: Content) -> some View {
        content
            .onHover { hovering = $0 }
            .onChange(of: hovering) { _, inside in
                if inside, monitor == nil {
                    monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { event in
                        action()
                        return event
                    }
                } else if !inside, let current = monitor {
                    NSEvent.removeMonitor(current)
                    monitor = nil
                }
            }
            .onDisappear {
                if let monitor { NSEvent.removeMonitor(monitor) }
                monitor = nil
            }
    }
}

private struct SpacePlaybackShortcut: ViewModifier {
    let toggle: () -> Void
    @State private var monitor: Any?

    func body(content: Content) -> some View {
        content
            .onAppear {
                guard monitor == nil else { return }
                monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
                    guard event.charactersIgnoringModifiers == " ",
                          event.modifierFlags.intersection(.deviceIndependentFlagsMask).isEmpty,
                          let window = event.window, window.isMainWindow, window.sheetParent == nil, window.attachedSheet == nil,
                          // Only the app's main window, not Settings.
                          !(window.identifier?.rawValue.contains("Settings") ?? false),
                          !Self.focusTakesSpace(window.firstResponder) else { return event }
                    toggle()
                    return nil
                }
            }
            .onDisappear {
                if let monitor { NSEvent.removeMonitor(monitor) }
                monitor = nil
            }
    }

    private static func focusTakesSpace(_ responder: NSResponder?) -> Bool {
        guard let view = responder as? NSView else { return false }
        if view is NSText || view is NSTextField || view is NSButton { return true }
        var ancestor: NSView? = view
        while let current = ancestor {
            if current is PlayerWebView.WebView { return true }
            ancestor = current.superview
        }
        return false
    }
}
