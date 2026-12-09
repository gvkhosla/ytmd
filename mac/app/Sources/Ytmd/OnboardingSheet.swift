import SwiftUI
import YtmdIntegration

/// First launch, three short steps: what you want from videos, who writes
/// the briefs, and a few channels to follow. Every step can be skipped
/// (Esc); Return continues. Shown once; Settings → Briefs runs it again.
struct OnboardingSheet: View {
    @Environment(AppState.self) private var state
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var step: Step = .style

    enum Step: Int, CaseIterable {
        case style, writer, channels

        var title: String {
            switch self {
            case .style: return "What do you want from videos?"
            case .writer: return "Who writes your briefs?"
            case .channels: return "Follow a few channels"
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Metrics.group) {
            VStack(alignment: .leading, spacing: Theme.Digest.lineSpacing) {
                Text("Step \(step.rawValue + 1) of \(Step.allCases.count)")
                    .sectionLabelStyle()
                Text(step.title)
                    .font(Theme.Fonts.title)
                    .tracking(-0.2)
                    .accessibilityAddTraits(.isHeader)
            }
            Group {
                switch step {
                case .style: OnboardingStyleStep()
                case .writer: OnboardingWriterStep()
                case .channels: OnboardingChannelsStep()
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Spacer(minLength: 0)
            Divider()
            buttons
        }
        .font(Theme.Fonts.callout)
        .padding(Theme.Metrics.wide)
        .frame(width: 520)
        .frame(minHeight: 440)
        .animation(Theme.motion(reduceMotion), value: step)
        .task { await state.refreshSubscriptions() }
    }

    private var buttons: some View {
        HStack {
            if step != .style {
                Button("Back") { step = Step(rawValue: step.rawValue - 1) ?? .style }
            }
            Spacer()
            // One button per outcome: only the first step can skip setup;
            // later steps have a single way forward, which Esc also takes.
            if step == .style {
                Button("Skip Setup", action: finish)
                    .keyboardShortcut(.cancelAction)
                    .help("Esc")
            } else {
                // Invisible but still in the hierarchy, so Esc keeps working.
                Button("", action: next).keyboardShortcut(.cancelAction).opacity(0).frame(width: 0, height: 0).accessibilityHidden(true)
            }
            Button(nextLabel, action: next)
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .help("Return")
        }
    }

    private var nextLabel: String {
        switch step {
        case .style: return "Continue"
        case .writer: return state.resolvedBriefWriter == nil ? "Continue Without Briefs" : "Continue"
        case .channels: return "Finish"
        }
    }

    private func next() {
        if let following = Step(rawValue: step.rawValue + 1) { step = following } else { finish() }
    }

    private func finish() {
        state.onboardingDone = true
        state.destination = .inbox
        dismiss()
        Task { await state.refreshFeeds() }
    }
}

private struct OnboardingStyleStep: View {
    @Environment(AppState.self) private var state

    var body: some View {
        @Bindable var state = state
        VStack(alignment: .leading, spacing: Theme.Metrics.compact) {
            Text("Every new video gets a short brief. Pick what it should focus on; you can change this any time.")
                .foregroundStyle(Theme.muted)
                .fixedSize(horizontal: false, vertical: true)
            Picker("Brief style", selection: $state.briefStyle.preset) {
                ForEach(BriefStyle.Preset.allCases) { preset in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(preset.name).font(Theme.Fonts.body.weight(.medium))
                        Text(preset.blurb).font(Theme.Fonts.callout).foregroundStyle(Theme.muted)
                    }
                    .padding(.vertical, 2)
                    .tag(preset)
                }
            }
            .pickerStyle(.radioGroup)
            .labelsHidden()
            .accessibilityLabel("Brief style")
            VStack(alignment: .leading, spacing: 6) {
                Text("What I care about (optional)").foregroundStyle(Theme.muted)
                CareAboutField()
                    .textFieldStyle(.roundedBorder)
                    .labelsHidden()
            }
            .padding(.top, 4)
        }
    }
}

private struct OnboardingWriterStep: View {
    @Environment(AppState.self) private var state
    @State private var showingKeys = false

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Metrics.compact) {
            Text("ytmd saves the video’s captions on your Mac. To write briefs it uses Codex (for ChatGPT) or Claude Code, free command-line tools, with the subscription you already have. You sign in once in Terminal; ytmd never sees it.")
                .foregroundStyle(Theme.muted)
                .fixedSize(horizontal: false, vertical: true)
            Form {
                ForEach(SubscriptionService.allCases) { service in
                    SubscriptionRow(service: service)
                }
                DisclosureGroup("Use an API key instead", isExpanded: $showingKeys) {
                    ForEach(BriefAPIProvider.allCases) { provider in
                        APIKeyField(provider: provider)
                    }
                    Text("The captions of each video you brief are sent to that company and billed to your key. Keys stay in your Keychain.")
                        .font(Theme.Fonts.caption)
                        .foregroundStyle(Theme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .formStyle(.grouped)
            .scrollDisabled(true)
            .padding(.horizontal, -Theme.Metrics.group)
            Text(statusLine)
                .foregroundStyle(state.resolvedBriefWriter == nil ? Theme.muted : Theme.ink)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.updatesFrequently)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await state.refreshSubscriptions() }
        }
    }

    private var statusLine: String {
        guard let writer = state.resolvedBriefWriter else {
            return state.isCheckingSubscriptions ? "Checking…" : "Sign in to one, or continue and get the digest without briefs."
        }
        return "Ready: \(writer.label) will write your briefs."
    }
}

private struct OnboardingChannelsStep: View {
    @Environment(AppState.self) private var state
    @State private var input = ""
    @State private var working: String?
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Metrics.compact) {
            Text("New uploads from these land in your Inbox. No YouTube sign-in.")
                .foregroundStyle(Theme.muted)
            VStack(alignment: .leading, spacing: 8) {
                ForEach(SuggestedChannel.all) { channel in
                    HStack(spacing: 8) {
                        Toggle(channel.name, isOn: Binding(
                            get: { state.channels.contains(channel.id) },
                            set: { toggle(channel, on: $0) }
                        ))
                        .toggleStyle(.checkbox)
                        .font(Theme.Fonts.body)
                        .disabled(working != nil)
                        if working == channel.id { ProgressView().controlSize(.mini) }
                    }
                }
            }
            HStack(spacing: 8) {
                TextField("Or paste an @handle or channel link", text: $input)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(followTyped)
                    .disabled(working != nil)
                Button("Follow", action: followTyped)
                    .disabled(input.trimmingCharacters(in: .whitespaces).isEmpty || working != nil)
            }
            if let error {
                Text(error).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
            }
            let others = state.channels.filter { id in !SuggestedChannel.all.contains { $0.id == id } }
            if !others.isEmpty {
                Text("Also following: " + others.map(state.channelName).joined(separator: ", "))
                    .foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func toggle(_ channel: SuggestedChannel, on: Bool) {
        guard on else { state.unfollow(channel.id); return }
        follow(channel.id, id: channel.id, name: channel.name)
    }

    private func followTyped() {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, working == nil else { return }
        follow(text, id: text, name: "that channel") { input = "" }
    }

    private func follow(_ input: String, id: String, name: String, done: @escaping () -> Void = {}) {
        working = id
        error = nil
        Task {
            do {
                try await state.follow(input)
                done()
            } catch {
                self.error = (error as? LocalizedError)?.errorDescription ?? "YouTube didn’t return \(name)’s feed. Try again."
            }
            working = nil
        }
    }
}
