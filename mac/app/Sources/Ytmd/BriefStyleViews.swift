import SwiftUI
import YtmdIntegration

/// Style, "What I care about" and length, bound to the default style. Used in
/// Settings → Briefs and in the setup sheet.
struct BriefStyleFields: View {
    @Environment(AppState.self) private var state
    var showsLength = true

    var body: some View {
        @Bindable var state = state
        Picker("Style", selection: $state.briefStyle.preset) {
            ForEach(BriefStyle.Preset.allCases) { preset in
                Text(preset.name).tag(preset)
            }
        }
        Text(state.briefStyle.preset.blurb)
            .font(Theme.Fonts.caption)
            .foregroundStyle(Theme.muted)
        CareAboutField()
        if showsLength {
            Picker("Length", selection: $state.briefStyle.length) {
                ForEach(BriefStyle.Length.allCases) { length in
                    Text(length.name).tag(length)
                }
            }
            .pickerStyle(.segmented)
        }
    }
}

/// "What I care about": a short note that steers every new brief.
struct CareAboutField: View {
    @Environment(AppState.self) private var state
    var onSubmit: () -> Void = {}

    var body: some View {
        @Bindable var state = state
        TextField("What I care about", text: Binding(
            get: { state.briefStyle.careAbout },
            set: { state.briefStyle.careAbout = String($0.prefix(BriefStyle.careAboutLimit)) }
        ), prompt: Text("e.g. I build iOS apps; skip hype; flag anything about pricing"))
            .onSubmit(onSubmit)
            .help("Briefs use this to choose what to stress and what to flag. Up to \(BriefStyle.careAboutLimit) characters.")
            .accessibilityLabel("What I care about")
    }
}

/// Edits "What I care about" from the video page.
struct CareAboutSheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Metrics.group) {
            VStack(alignment: .leading, spacing: Theme.Digest.lineSpacing) {
                Text("What do you care about?").font(Theme.Fonts.title)
                Text("New briefs use this to choose what to stress and what to flag.")
                    .font(Theme.Fonts.callout)
                    .foregroundStyle(Theme.muted)
            }
            CareAboutField(onSubmit: { dismiss() })
                .textFieldStyle(.roundedBorder)
                .labelsHidden()
            HStack {
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
            }
        }
        .font(Theme.Fonts.callout)
        .padding(Theme.Metrics.wide)
        .frame(width: Theme.Digest.sheetWidth)
        .onExitCommand { dismiss() }
    }
}

/// "Briefs: ChatGPT · Key takeaways" in the sidebar footer. Opens a
/// popover that says what is set up, what runs where, and how to change it.
struct BriefSetupStatus: View {
    @Environment(AppState.self) private var state
    @State private var showing = false

    var body: some View {
        Button { showing.toggle() } label: {
            HStack(spacing: 6) {
                Circle()
                    .fill(state.resolvedBriefWriter == nil ? Theme.faint : Theme.muted)
                    .frame(width: 6, height: 6)
                    .accessibilityHidden(true)
                Text(line).lineLimit(1).truncationMode(.tail)
                Spacer(minLength: 0)
            }
            .font(Theme.Fonts.caption)
            .foregroundStyle(Theme.muted)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("How briefs are set up")
        .accessibilityLabel(line)
        .accessibilityHint("Shows how briefs are set up and how to change it")
        .popover(isPresented: $showing, arrowEdge: .top) {
            BriefSetupPopover(close: { showing = false }).environment(state)
        }
    }

    private var line: String {
        BriefStyle.statusLine(writer: state.resolvedBriefWriter?.label, style: state.briefStyle)
    }
}

private struct BriefSetupPopover: View {
    @Environment(AppState.self) private var state
    let close: () -> Void

    var body: some View {
        @Bindable var state = state
        VStack(alignment: .leading, spacing: Theme.Metrics.compact) {
            Text("Briefs").font(Theme.Fonts.headline)
            row("Written by", writer)
            row("Style", state.briefStyle.label + (state.briefStyle.careAbout.isEmpty ? "" : " · “\(BriefStyle.sanitize(state.briefStyle.careAbout))”"))
            Divider()
            Text("What happens").sectionLabelStyle()
            line("Captions are saved from YouTube to this Mac.")
            line(writerLine)
            line("Captions and briefs are kept in \(state.activeLibrary).")
            Divider()
            Picker("Style", selection: $state.briefStyle.preset) {
                ForEach(BriefStyle.Preset.allCases) { Text($0.name).tag($0) }
            }
            .help("New briefs use this style. Existing briefs keep theirs.")
            HStack {
                Button("Run Setup Again") {
                    close()
                    state.showOnboarding = true
                }
                Spacer()
                SettingsLink { Text("Open Settings") }
            }
        }
        .font(Theme.Fonts.callout)
        .padding(Theme.Metrics.group)
        .frame(width: 340)
    }

    private var writer: String {
        guard let backend = state.resolvedBriefWriter else { return "Not set up" }
        if case .agent(let agent, _) = backend, let service = SubscriptionService(agent: agent) {
            return "\(service.name), through \(agent.label)"
        }
        return backend.label
    }

    private var writerLine: String {
        switch state.resolvedBriefWriter {
        case .agent(let agent, _)?:
            if let service = SubscriptionService(agent: agent) {
                return "\(service.name) reads them through \(agent.label), a free command-line tool, and writes the brief with the subscription you already have. You signed in once in Terminal; ytmd never sees it."
            }
            return "\(agent.label) reads them and writes the brief, with its tools turned off."
        case .api(let provider)?:
            return "They are sent to \(provider.vendor) with your key, which stays in your Keychain."
        case nil:
            return "No briefs yet: sign in with ChatGPT or Claude to get them."
        }
    }

    private func row(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(label).foregroundStyle(Theme.muted).frame(width: 80, alignment: .leading)
            Text(value).foregroundStyle(Theme.ink).fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }

    private func line(_ text: String) -> some View {
        Text(text).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
    }
}
