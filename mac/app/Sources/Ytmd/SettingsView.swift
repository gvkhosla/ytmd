import SwiftUI
import YtmdIntegration

/// Three things: how briefs are written, where the library lives, and,
/// folded away, the tools behind them.
struct SettingsView: View {
    @Environment(AppState.self) private var state
    @State private var showingAdvanced = false

    var body: some View {
        Form {
            briefs
            library
            if state.doctor?.ytDlpError != nil {
                Section("Captions") { ytDlp }
            }
            Section {
                DisclosureGroup("Advanced", isExpanded: $showingAdvanced) {
                    advanced
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 620)
        .frame(minHeight: 420, idealHeight: 460)
        .task { await state.loadDoctor() }
        .task(id: showingAdvanced) {
            guard showingAdvanced else { return }
            await state.checkAgentIntegration()
        }
    }

    @ViewBuilder
    private var briefs: some View {
        @Bindable var state = state
        Section("Briefs") {
            Picker("Write briefs with", selection: $state.briefAgentChoice) {
                Text(automaticLabel).tag("")
                ForEach(BriefAgent.allCases) { agent in
                    Text(agent.executable() == nil ? "\(agent.label) (not installed)" : agent.label)
                        .tag(agent.rawValue)
                }
                Divider()
                ForEach(BriefAPIProvider.allCases) { provider in
                    Text(provider.choiceLabel).tag(provider.rawValue)
                }
            }
            if case .api(let provider) = state.briefWriterChoice {
                APIKeyField(provider: provider)
            } else if state.resolvedBriefWriter == nil {
                // Nothing can write briefs: offer both keys without a trip through the picker.
                ForEach(BriefAPIProvider.allCases) { APIKeyField(provider: $0) }
            }
            Toggle("Write a brief whenever I save a video", isOn: $state.autoBrief)
            Toggle("Save and brief new uploads from channels I follow", isOn: $state.autoBriefInbox)
                .disabled(!state.autoBrief)
            note(privacyNote)
        }
    }

    private var library: some View {
        Section("Library") {
            LabeledContent("Folder") {
                HStack(spacing: 8) {
                    Text(state.activeLibrary)
                        .font(.callout)
                        .foregroundStyle(state.libraryPath.isEmpty ? Theme.muted : Theme.ink)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                    Button("Choose…") { state.chooseLibraryFolder() }
                    if !state.libraryPath.isEmpty {
                        Button("Use Default") { state.libraryPath = "" }
                    }
                }
                .disabled(state.isImporting)
            }
        }
    }

    /// yt-dlp, the ytmd CLI and agent skill, and the engine. Checked only
    /// when opened, so Settings never waits on a process.
    @ViewBuilder
    private var advanced: some View {
        if state.doctor?.ytDlpError == nil { ytDlp }
        AgentSetupSettings()
        LabeledContent("Version", value: Engine.version)
        ForEach(state.doctor?.notes ?? [], id: \.self) { note($0) }
    }

    @ViewBuilder
    private var ytDlp: some View {
        LabeledContent("yt-dlp") {
            HStack(spacing: 8) {
                Text(state.ytDlpPath.isEmpty ? (state.doctor?.ytDlpPath ?? "Not found") : state.ytDlpPath)
                    .font(.callout)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                Button("Choose…") { state.chooseYtDlpBinary() }
                if !state.ytDlpPath.isEmpty {
                    Button("Auto-detect") { state.ytDlpPath = "" }
                }
            }
            .disabled(state.isImporting)
        }
        if let problem = state.doctor?.ytDlpError {
            note(problem).foregroundStyle(Theme.ink)
        } else if state.ytDlpPath.isEmpty, state.doctor?.ytDlpPath?.hasSuffix(".app/Contents/Resources/bin/yt-dlp") == true {
            note("Bundled with the app (The Unlicense). Used only to read a video's details and one caption track. ytmd never downloads media.")
        } else {
            note("Used only to read a video's details and one caption track. ytmd never downloads media.")
        }
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(Theme.muted)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var automaticLabel: String {
        BriefBackend.resolve(.automatic, hasKey: { state.savedAPIKeys.contains($0) })
            .map { "Automatic (\($0.label))" } ?? "Automatic (none found)"
    }

    /// Says where the captions go for the writer that will actually be used.
    private var privacyNote: String {
        switch state.resolvedBriefWriter {
        case .api(let provider)?:
            return "The saved captions of each video you brief are sent to \(provider.vendor) with your key. Nothing else leaves your Mac."
        case .agent?:
            return "Your agent reads only the saved captions, with its tools turned off, and prints a brief. ytmd uploads nothing itself."
        case nil:
            return "Install Pi, Claude Code, or Codex, or paste an API key above. Until then the Inbox works without briefs."
        }
    }
}

/// Paste, save, or remove one provider's key. The saved key is never shown
/// again; it lives only in the Keychain.
private struct APIKeyField: View {
    @Environment(AppState.self) private var state
    let provider: BriefAPIProvider
    @State private var draft = ""

    var body: some View {
        LabeledContent("\(provider.vendor) key") {
            HStack(spacing: 8) {
                if state.savedAPIKeys.contains(provider) {
                    Text("Saved in Keychain").font(.callout).foregroundStyle(Theme.muted)
                    Button("Remove") { state.removeAPIKey(for: provider) }
                } else {
                    SecureField("Paste key", text: $draft)
                        .textFieldStyle(.roundedBorder)
                        .frame(maxWidth: 260)
                        .onSubmit(save)
                    Button("Save", action: save)
                        .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        .onChange(of: provider) { draft = "" }
    }

    private func save() {
        state.saveAPIKey(draft, for: provider)
        draft = ""
    }
}

/// One place for engine outcomes, so failures are never silent.
struct BannerView: View {
    @Environment(AppState.self) private var state
    @Environment(\.openSettings) private var openSettings
    let banner: Banner

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon)
                .foregroundStyle(iconColor)
                .font(.callout)
            VStack(alignment: .leading, spacing: 3) {
                Text(banner.title)
                    .font(Theme.Fonts.callout.weight(.semibold))
                    .foregroundStyle(Theme.ink)
                Text(banner.message)
                    .font(Theme.Fonts.callout)
                    .foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            if let action = banner.action {
                Button(action.label) {
                    state.banner = nil
                    switch action {
                    case .openSettings: openSettings()
                    case .setUpAgents: state.showSetupSheet = true
                    }
                }
                .buttonStyle(.borderless)
            }
            Button {
                state.banner = nil
            } label: {
                Image(systemName: "xmark")
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Dismiss message")
        }
        .padding(Theme.Metrics.compact)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: Theme.Metrics.controlRadius))
        .hairlineBorder()
        .shadow(color: .black.opacity(0.12), radius: 8, y: 3)
        .frame(maxWidth: 520)
        .padding(Theme.Metrics.group)
        .transition(.opacity)
        .accessibilityElement(children: .contain)
        .onAppear(perform: announce)
        .onChange(of: banner.id) { announce() }
    }

    /// Errors are spoken; VoiceOver doesn't read an overlay that appears on its own.
    private func announce() {
        guard banner.kind == .error else { return }
        AccessibilityNotification.Announcement("\(banner.title). \(banner.message)").post()
    }

    private var icon: String {
        switch banner.kind {
        case .error: return "exclamationmark.triangle.fill"
        case .success: return "checkmark.circle.fill"
        case .info: return "info.circle"
        }
    }

    private var iconColor: Color {
        switch banner.kind {
        case .error: return .orange
        case .success: return Theme.green
        case .info: return Theme.muted
        }
    }
}
