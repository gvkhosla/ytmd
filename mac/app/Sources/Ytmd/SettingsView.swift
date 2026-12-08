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
            Section {
                DisclosureGroup("Advanced", isExpanded: $showingAdvanced) {
                    advanced
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 620)
        .frame(minHeight: 420, idealHeight: 460)
        .task(id: showingAdvanced) {
            guard showingAdvanced else { return }
            await state.loadDoctor()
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
            }
            Toggle("Write a brief whenever I save a video", isOn: $state.autoBrief)
            Toggle("Save and brief new uploads from channels I follow", isOn: $state.autoBriefInbox)
                .disabled(!state.autoBrief)
            note("Your agent reads only the saved captions, with its tools turned off, and prints a brief. Nothing is uploaded by ytmd.")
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
        } else {
            note("Used only to read a video's details and one caption track. ytmd never downloads media.")
        }
        AgentSetupSettings()
        LabeledContent("Engine", value: "\(Engine.version) · library schema \(state.doctor?.schema ?? 0)")
        ForEach(state.doctor?.notes ?? [], id: \.self) { note($0) }
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(Theme.muted)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var automaticLabel: String {
        BriefAgent.resolve(preferred: nil).map { "Automatic (\($0.0.label))" } ?? "Automatic (none found)"
    }
}

/// One place for engine outcomes, so failures are never silent.
struct BannerView: View {
    @Environment(AppState.self) private var state
    let banner: Banner

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon)
                .foregroundStyle(iconColor)
                .font(.callout)
            VStack(alignment: .leading, spacing: 3) {
                Text(banner.title)
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(Theme.ink)
                Text(banner.message)
                    .font(.caption)
                    .foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
                if let code = banner.code {
                    Text(code)
                        .font(.system(.caption2, design: .monospaced))
                        .foregroundStyle(Theme.muted)
                }
            }
            Spacer(minLength: 0)
            if let command = banner.command {
                Button("Copy command") { state.copy(command) }
                    .buttonStyle(.borderless)
                    .help("Copy the equivalent CLI command")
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
