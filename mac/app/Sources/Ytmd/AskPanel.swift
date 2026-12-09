import AppKit
import SwiftUI
import YtmdIntegration

/// Ask about this video: a question field, three starters from the brief's
/// moments, and the answers so far, each claim linked to the second it is said.
struct AskPanel: View {
    @Environment(AppState.self) private var state
    let payload: TranscriptPayload
    var maxHistoryHeight: CGFloat = 320

    @State private var question = ""
    @State private var confirmingClear = false
    @FocusState private var fieldFocused: Bool

    private var id: String { payload.video.id }

    var body: some View {
        let thread = state.askThread(for: id)
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text("Ask").sectionLabelStyle()
                Spacer()
                if !thread.exchanges.isEmpty, state.askRuns[id] == nil {
                    Button("Clear") { confirmingClear = true }
                        .buttonStyle(.link)
                        .font(Theme.Fonts.caption)
                        .help("Remove the questions and answers saved for this video")
                        .confirmationDialog("Clear questions about this video?", isPresented: $confirmingClear) {
                            Button("Clear", role: .destructive) { state.clearAsk(for: id) }
                            Button("Keep", role: .cancel) {}
                        }
                }
            }
            // Saved answers, a running question and its errors stay visible
            // even if the writer goes away; only new questions need one.
            if !thread.exchanges.isEmpty || state.askRuns[id] != nil { history(thread) }
            if let error = state.askErrors[id] {
                Text(error)
                    .font(Theme.Fonts.callout)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel("Question failed: \(error)")
            }
            if state.resolvedBriefWriter == nil {
                Text(AppState.noAskWriter)
                    .font(Theme.Fonts.callout)
                    .foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
                SettingsLink { Text("Open Settings") }
            } else {
                field
                if thread.exchanges.isEmpty, state.askRuns[id] == nil { suggestions }
            }
        }
        .onChange(of: state.askFocusPending) { _, pending in takeFocus(pending) }
        .onAppear { takeFocus(state.askFocusPending) }
    }

    private var field: some View {
        TextField("Ask about this video…", text: $question)
            .textFieldStyle(.roundedBorder)
            .font(Theme.Fonts.callout)
            .focused($fieldFocused)
            .disabled(state.askRuns[id] != nil)
            .onSubmit(send)
            .help("Ask a question answered from the captions (⌘L)")
            .accessibilityLabel("Ask about this video")
    }

    private var suggestions: some View {
        let questions = AskWriter.suggestions(from: state.brief(for: id))
        return VStack(alignment: .leading, spacing: 4) {
            ForEach(questions, id: \.self) { suggestion in
                Button(suggestion) { send(suggestion) }
                    .buttonStyle(.link)
                    .font(Theme.Fonts.callout)
                    .multilineTextAlignment(.leading)
                    .help("Ask this")
            }
        }
    }

    private func history(_ thread: AskThread) -> some View {
        let content = VStack(alignment: .leading, spacing: Theme.Metrics.compact) {
            ForEach(thread.exchanges) { exchange in
                AskExchangeView(exchange: exchange, payload: payload).id(exchange.id)
            }
            if let run = state.askRuns[id] {
                AskRunView(run: run) { state.cancelAsk(for: id) }.id("run")
            }
        }
        return ScrollViewReader { proxy in
            ViewThatFits(in: .vertical) {
                content.fixedSize(horizontal: false, vertical: true)
                ScrollView { content.padding(.trailing, 8) }
                    .frame(height: maxHistoryHeight)
                    .onAppear { scrollToEnd(proxy, thread) }
                    .onChange(of: thread.exchanges.count) { _, _ in scrollToEnd(proxy, thread) }
                    .onChange(of: state.askRuns[id]?.partial) { _, _ in scrollToEnd(proxy, thread) }
            }
            .frame(maxHeight: maxHistoryHeight)
        }
    }

    private func scrollToEnd(_ proxy: ScrollViewProxy, _ thread: AskThread) {
        if state.askRuns[id] != nil { proxy.scrollTo("run", anchor: .bottom) }
        else if let last = thread.exchanges.last { proxy.scrollTo(last.id, anchor: .bottom) }
    }

    /// ⌘L may switch to the brief first; the field takes focus once it is on screen.
    private func takeFocus(_ pending: Bool) {
        guard pending else { return }
        state.askFocusPending = false
        fieldFocused = true
    }

    private func send() { send(question) }

    private func send(_ text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        state.ask(text, about: id)
        if state.askRuns[id] != nil { question = "" }
    }
}

/// Progress for a question: the current step with elapsed seconds, and Stop.
private struct AskRunView: View {
    let run: AskRun
    let cancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(run.question).font(Theme.Fonts.callout.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
            if !run.partial.isEmpty {
                Text(run.partial)
                    .font(Theme.Fonts.callout)
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                StageLabel(stage: stage)
                Button("Stop", action: cancel).buttonStyle(.link).font(Theme.Fonts.callout)
                Spacer(minLength: 0)
            }
        }
        .accessibilityElement(children: .contain)
    }

    /// The same step-and-seconds wording as saves and briefs.
    private var stage: VideoStage {
        switch run.phase {
        case .reading: return .readingTranscript
        case .asking: return run.partial.isEmpty ? .asking(writer: run.writer, since: run.started) : .answering(since: run.started)
        }
    }
}

/// One answered question: the answer with timestamp links, then its quotes.
private struct AskExchangeView: View {
    @Environment(AppState.self) private var state
    let exchange: AskExchange
    let payload: TranscriptPayload

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(exchange.question)
                .font(Theme.Fonts.callout.weight(.semibold))
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            if !exchange.answer.covered {
                Text("Not covered in this video")
                    .font(Theme.Fonts.caption)
                    .foregroundStyle(Theme.muted)
                    .accessibilityLabel("Not covered in this video.")
            }
            Text(answerText)
                .font(Theme.Fonts.callout)
                .lineSpacing(3)
                .foregroundStyle(exchange.answer.covered ? Theme.ink : Theme.muted)
                .tint(Theme.green)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
                .environment(\.openURL, OpenURLAction { url in
                    guard let seconds = AskLink.seconds(url) else { return .systemAction }
                    open(seconds)
                    return .handled
                })
            if !exchange.answer.citations.isEmpty {
                quotes
            } else if exchange.answer.covered {
                Text("No quotes could be checked against the captions.")
                    .font(Theme.Fonts.caption)
                    .foregroundStyle(Theme.muted)
            }
            Text(footer)
                .font(Theme.Fonts.caption)
                .foregroundStyle(Theme.faint)
        }
        .accessibilityElement(children: .contain)
    }

    /// Timestamps become green links that seek the player.
    private var answerText: AttributedString {
        var result = AttributedString()
        for segment in exchange.answer.segments {
            switch segment {
            case .text(let text):
                result += AttributedString(text)
            case .time(let seconds, _):
                var chip = AttributedString(Format.timestamp(seconds))
                chip.link = AskLink.url(seconds)
                chip.font = Theme.Fonts.time
                chip.foregroundColor = Theme.green
                chip.underlineStyle = Text.LineStyle?.none
                result += chip
            }
        }
        return result
    }

    private var quotes: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(exchange.answer.citations, id: \.self) { citation in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    PlayerTimestamp(seconds: citation.seconds, videoID: payload.video.id)
                    Text("“\(citation.quote)”")
                        .font(Theme.Fonts.callout.italic())
                        .foregroundStyle(Theme.muted)
                        .lineLimit(3)
                        .fixedSize(horizontal: false, vertical: true)
                    if !citation.verified {
                        Text("Paraphrased").font(Theme.Fonts.caption).foregroundStyle(Theme.faint)
                    }
                    Spacer(minLength: 0)
                }
                .help(citation.verified ? "Found word for word in the saved captions" : "Not found word for word in the captions. The time points at the passage that shares most of its words.")
                .accessibilityElement(children: .combine)
                .accessibilityHint(citation.verified ? "Verified in the captions" : "Paraphrased")
            }
        }
        .padding(.leading, 2)
    }

    private var footer: String {
        let verified = exchange.answer.citations.filter(\.verified).count
        var parts = [exchange.seconds.map { "Answered by \(exchange.agent) in \(Int($0.rounded()))s" } ?? "Answered by \(exchange.agent)"]
        if !exchange.answer.citations.isEmpty { parts.append("\(verified) of \(exchange.answer.citations.count) quotes found") }
        if exchange.answer.retrieved { parts.append("from the parts that match your question") }
        return parts.joined(separator: " · ")
    }

    /// Click seeks the in-app player; Option-click opens YouTube at that time.
    private func open(_ seconds: Double) {
        if NSEvent.modifierFlags.contains(.option) {
            if let url = PlayerTimestamp.youtubeURL(payload.video.id, at: seconds) { NSWorkspace.shared.open(url) }
            return
        }
        state.seek(to: seconds)
        highlight(seconds)
    }

    private func highlight(_ seconds: Double) {
        state.highlightedPassage = payload.passages.last { $0.start <= seconds + 0.001 }?.passageIndex
    }
}

/// In-answer timestamp links. Handled inside the app, never opened.
enum AskLink {
    static func url(_ seconds: Double) -> URL { URL(string: "ytmd-ask:seek?t=\(seconds)")! }

    static func seconds(_ url: URL) -> Double? {
        guard url.scheme == "ytmd-ask" else { return nil }
        return URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "t" }?.value.flatMap(Double.init)
    }
}
