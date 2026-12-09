import AppKit
import SwiftUI
import YtmdIntegration

/// Three things: how briefs are written, where the library lives, and,
/// folded away, the tools behind them.
struct SettingsView: View {
    @Environment(AppState.self) private var state
    @State private var showingAdvanced = false
    @State private var showingOtherWriters = false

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
                ForEach(SubscriptionService.allCases) { service in
                    Text(service.name).tag(service.agent.rawValue)
                }
                // Other writers are chosen below; listed here only while in use.
                if !isPrimaryChoice {
                    Text(otherChoiceLabel).tag(state.briefAgentChoice)
                }
            }
            ForEach(SubscriptionService.allCases) { service in
                SubscriptionRow(service: service)
            }
            Toggle("Write a brief whenever I save a video", isOn: $state.autoBrief)
            Toggle("Save and brief new uploads from channels I follow", isOn: $state.autoBriefInbox)
                .disabled(!state.autoBrief)
            note(privacyNote)
            DisclosureGroup("Other ways to write briefs", isExpanded: $showingOtherWriters) {
                OtherWriters()
            }
            Button("Run Setup Again") {
                // The setup sheet opens over the main window.
                NSApp.keyWindow?.close()
                state.showOnboarding = true
            }
                .help("Choose a style, a writer and channels again")
        }
        Section {
            BriefStyleFields()
            note("New briefs use this style. Briefs you already have keep theirs; rewrite one from its page.")
        } header: {
            Text("Style")
        }
        .task { await state.refreshSubscriptions() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await state.refreshSubscriptions() }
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
        } else if state.ytDlpPath.isEmpty, state.doctor?.ytDlpPath?.hasSuffix(".app/Contents/Resources/yt-dlp/yt-dlp") == true {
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

    private var isPrimaryChoice: Bool {
        switch state.briefWriterChoice {
        case .automatic: return true
        case .agent(let agent): return SubscriptionService(agent: agent) != nil
        case .api: return false
        }
    }

    private var otherChoiceLabel: String {
        switch state.briefWriterChoice {
        case .api(let provider): return provider.choiceLabel
        case .agent(let agent): return agent.label
        case .automatic: return ""
        }
    }

    private var automaticLabel: String {
        BriefBackend.resolve(.automatic, hasKey: { state.savedAPIKeys.contains($0) }, status: { state.subscriptionStatus[$0] })
            .map { "Automatic (\($0.label))" } ?? "Automatic"
    }

    /// Says where the captions go for the writer that will actually be used.
    private var privacyNote: String {
        switch state.resolvedBriefWriter {
        case .api(let provider)?:
            return "The saved captions of each video you brief are sent to \(provider.vendor) with your key. Nothing else leaves your Mac."
        case .agent(let agent, _)?:
            if let service = SubscriptionService(agent: agent) {
                return "\(service.agent.label) sends only the saved captions to \(service.name), with its tools turned off; ytmd never sees your sign-in."
            }
            return "\(agent.label) reads only the saved captions, with its tools turned off, and prints a brief. ytmd uploads nothing itself."
        case nil:
            return "Sign in with ChatGPT or Claude above to get briefs. Until then the Inbox works without them."
        }
    }
}

/// One subscription: its name, the CLI it goes through, and whether it is
/// ready, with the one action that makes it ready.
struct SubscriptionRow: View {
    @Environment(AppState.self) private var state
    @Environment(\.openURL) private var openURL
    let service: SubscriptionService

    var body: some View {
        LabeledContent {
            HStack(spacing: 8) {
                Text(statusText)
                    .font(.callout)
                    .foregroundStyle(Theme.muted)
                    .help(helpText)
                action
            }
        } label: {
            Text(service.name)
            Text(service.via)
        }
    }

    private var status: SubscriptionStatus? { state.subscriptionStatus[service] }

    private var statusText: String {
        switch status {
        case nil: return "Checking…"
        case .notInstalled?: return "Not installed"
        case .signedOut?: return "Not signed in"
        case .signedIn(true, _)?: return "Signed in with your \(service.name) subscription"
        case .signedIn(false, _)?: return "Using an API key, not your plan"
        case .unknown?: return "Couldn’t check sign-in"
        }
    }

    private var helpText: String {
        switch status {
        case .unknown(let message)?: return message
        case .signedIn(_, let detail)?: return "\(service.agent.label): \(detail)"
        default: return ""
        }
    }

    @ViewBuilder
    private var action: some View {
        switch status {
        case .notInstalled?:
            Button("Install \(service.agent.label)…") { openURL(service.installURL) }
                .buttonStyle(.link)
                .help("Opens the \(service.agent.label) setup page")
        case .signedOut?, .signedIn(false, _)?:
            Button(status == .signedOut ? "Sign In…" : "Use Your Subscription…") { state.signIn(service) }
                .help("Opens Terminal to sign in with \(service.agent.label). ytmd never sees your password or tokens.")
        case .unknown?:
            Button("Check Again") { Task { await state.refreshSubscriptions() } }
                .disabled(state.isCheckingSubscriptions)
        default:
            EmptyView()
        }
    }
}

/// Pi and API keys: still fully working, folded away under the subscriptions.
private struct OtherWriters: View {
    @Environment(AppState.self) private var state

    var body: some View {
        LabeledContent("Pi") {
            HStack(spacing: 8) {
                if BriefAgent.pi.executable() == nil {
                    Text("Not installed").font(.callout).foregroundStyle(Theme.muted)
                } else if state.briefWriterChoice == .agent(.pi) {
                    Text("In use").font(.callout).foregroundStyle(Theme.muted)
                } else {
                    Button("Use Pi") { state.briefAgentChoice = BriefAgent.pi.rawValue }
                }
            }
        }
        ForEach(BriefAPIProvider.allCases) { provider in
            APIKeyField(provider: provider)
        }
        Text("With an API key, the saved captions of each video you brief are sent to that provider and billed to your key. Keys stay in your Keychain.")
            .font(.caption)
            .foregroundStyle(Theme.muted)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// Paste, save, or remove one provider's key. The saved key is never shown
/// again; it lives only in the Keychain.
struct APIKeyField: View {
    @Environment(AppState.self) private var state
    let provider: BriefAPIProvider
    @State private var draft = ""

    var body: some View {
        LabeledContent(provider.choiceLabel) {
            HStack(spacing: 8) {
                if state.savedAPIKeys.contains(provider) {
                    Text(state.briefWriterChoice == .api(provider) ? "In use · saved in Keychain" : "Saved in Keychain")
                        .font(.callout).foregroundStyle(Theme.muted)
                    if state.briefWriterChoice != .api(provider) {
                        Button("Use") { state.briefAgentChoice = provider.rawValue }
                    }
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
