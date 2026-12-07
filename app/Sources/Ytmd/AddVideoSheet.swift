import SwiftUI

/// Import one video, a playlist, or a channel. Captions are required: this app
/// never downloads audio and never transcribes.
struct AddVideoSheet: View {
    @Environment(AppState.self) private var state
    @Environment(\.dismiss) private var dismiss

    @State private var url: String
    @State private var language = ""
    @State private var useCookies = false
    @State private var browser = "safari"
    @FocusState private var urlFocused: Bool

    init(prefill: String = "") {
        _url = State(initialValue: prefill)
    }

    private let browsers = ["safari", "chrome", "edge", "firefox", "brave", "chromium", "opera", "vivaldi", "whale"]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider().overlay(Theme.hairline)
            ScrollView {
                VStack(alignment: .leading, spacing: Theme.Metrics.group) {
                    urlField
                    languageField
                    cookiesDisclosure
                    if !state.importItems.isEmpty {
                        importList
                    }
                }
                .padding(Theme.Metrics.wide)
            }
            Divider().overlay(Theme.hairline)
            footer
        }
        .frame(width: 560, height: 520)
        .background(Theme.paper)
        .onAppear { urlFocused = true }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Add a video")
                .font(.title3.weight(.semibold))
                .foregroundStyle(Theme.ink)
            Text("Saves the caption track locally. A playlist or channel URL expands into individual videos.")
                .font(.caption)
                .foregroundStyle(Theme.muted)
        }
        .padding(.horizontal, Theme.Metrics.wide)
        .padding(.vertical, Theme.Metrics.group)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var urlField: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("YouTube URL or video ID")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(Theme.ink)
            TextField("https://youtu.be/DHjqpvDnNGE", text: $url)
                .textFieldStyle(.roundedBorder)
                .focused($urlFocused)
                .onSubmit(startImport)
                .disabled(state.isImporting)
                .accessibilityLabel("YouTube URL or video ID")
            Text("Watch, youtu.be, shorts, live, and embed links all work.")
                .font(.caption)
                .foregroundStyle(Theme.muted)
        }
    }

    private var languageField: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Caption language (optional)")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(Theme.ink)
            TextField("Leave empty for English or the original track", text: $language)
                .textFieldStyle(.roundedBorder)
                .disabled(state.isImporting)
                .accessibilityLabel("Caption language code")
            Text("Use a code such as en, en-US, or ja. The app never falls back to an arbitrary machine translation.")
                .font(.caption)
                .foregroundStyle(Theme.muted)
        }
    }

    private var cookiesDisclosure: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle("Use browser cookies", isOn: $useCookies)
                .toggleStyle(.checkbox)
                .accessibilityHint("Reads cookies from a browser you choose")
            if useCookies {
                VStack(alignment: .leading, spacing: 8) {
                    Picker("Browser", selection: $browser) {
                        ForEach(browsers, id: \.self) { name in
                            Text(name.capitalized).tag(name)
                        }
                    }
                    .frame(maxWidth: 240)
                    .accessibilityLabel("Browser to read cookies from")
                    Text("This reads session cookies from the browser you select. It may still fail if captions are unavailable.")
                        .font(.caption)
                        .foregroundStyle(Theme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.leading, Theme.Metrics.group)
            }
        }
    }

    private var importList: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Progress")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(Theme.ink)
            VStack(alignment: .leading, spacing: 0) {
                ForEach(state.importItems) { item in
                    HStack(alignment: .top, spacing: 8) {
                        icon(for: item.status)
                            .frame(width: 16)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.title ?? item.id)
                                .font(.callout)
                                .foregroundStyle(Theme.ink)
                                .lineLimit(1)
                            Text(item.message ?? item.status.label)
                                .font(.caption)
                                .foregroundStyle(item.status == .failed ? Theme.ink : Theme.muted)
                                .lineLimit(3)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.vertical, 6)
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("\(item.title ?? item.id): \(item.status.label). \(item.message ?? "")")
                }
            }
            .padding(Theme.Metrics.compact)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.ink.opacity(0.03), in: RoundedRectangle(cornerRadius: Theme.Metrics.controlRadius))
            .hairlineBorder()
        }
    }

    private func icon(for status: ImportItem.Status) -> some View {
        Group {
            switch status {
            case .waiting:
                Image(systemName: "circle.dashed").foregroundStyle(Theme.muted)
            case .running:
                ProgressView().controlSize(.small)
            case .saved:
                Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.green)
            case .existing:
                Image(systemName: "checkmark.circle").foregroundStyle(Theme.muted)
            case .failed:
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.ink)
            case .skipped:
                Image(systemName: "minus.circle").foregroundStyle(Theme.muted)
            }
        }
        .font(.callout)
        .accessibilityHidden(true)
    }

    private var footer: some View {
        HStack(spacing: 10) {
            if let banner = state.banner, banner.kind == .error {
                VStack(alignment: .leading, spacing: 2) {
                    Text(banner.title)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Theme.ink)
                    Text(banner.message)
                        .font(.caption)
                        .foregroundStyle(Theme.muted)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                    if let command = banner.command {
                        Text(command)
                            .font(.caption2.monospaced())
                            .foregroundStyle(Theme.muted)
                            .textSelection(.enabled)
                            .lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                Text("Captions must be available. Nothing is downloaded except one caption track.")
                    .font(.caption)
                    .foregroundStyle(Theme.muted)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            Button(state.isImporting ? (state.importStopRequested ? "Stopping…" : "Stop After Current") : "Close") {
                if state.isImporting { state.importStopRequested = true }
                else { dismiss() }
            }
            .keyboardShortcut(.cancelAction)
            .disabled(state.isImporting && state.importStopRequested)
            .help("During import, the current request finishes; remaining videos are not requested.")

            Button {
                startImport()
            } label: {
                if state.isImporting {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text("Saving…")
                    }
                } else {
                    Text("Import")
                }
            }
            .buttonStyle(.borderedProminent)
            .tint(Theme.green)
            .keyboardShortcut(.defaultAction)
            .disabled(state.isImporting || url.trimmingCharacters(in: .whitespaces).isEmpty)
        }
        .padding(.horizontal, Theme.Metrics.wide)
        .padding(.vertical, Theme.Metrics.compact)
    }

    private func startImport() {
        let trimmed = url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !state.isImporting else { return }
        state.banner = nil
        let language = language.trimmingCharacters(in: .whitespaces).isEmpty ? nil : language.trimmingCharacters(in: .whitespaces)
        let browserChoice = useCookies ? browser : nil
        Task {
            await state.importVideo(url: trimmed, language: language, browser: browserChoice)
            if !state.importItems.isEmpty && state.importItems.allSatisfy({ $0.status == .saved || $0.status == .existing }) {
                dismiss()
            }
        }
    }
}
