import AppKit
import Foundation
import Observation
import SwiftUI
import YtmdIntegration

/// What the sidebar has selected.
enum Destination: Hashable {
    case inbox
    case library
    case channel(String)
}

enum DetailTab: String, CaseIterable, Identifiable {
    case brief
    case transcript
    case outline
    case info

    var id: String { rawValue }
    var label: String {
        switch self {
        case .brief: return "Brief"
        case .transcript: return "Transcript"
        case .outline: return "Outline"
        case .info: return "Details"
        }
    }
}

enum BannerKind {
    case error
    case success
    case info
}

struct Banner: Identifiable, Equatable {
    let id = UUID()
    var kind: BannerKind
    var title: String
    var message: String
    var code: String?
    var command: String?
}

/// One row of an in-progress import, so a playlist shows its own progress
/// instead of a spinner that never explains itself.
struct ImportItem: Identifiable, Equatable {
    let id: String
    var title: String?
    var status: Status
    var message: String?

    enum Status: Equatable {
        case waiting
        case running
        case saved
        case existing
        case failed
        case skipped

        var label: String {
            switch self {
            case .waiting: return "Waiting"
            case .running: return "Saving"
            case .saved: return "Saved"
            case .existing: return "Already saved"
            case .failed: return "Failed"
            case .skipped: return "Not attempted"
            }
        }
    }
}

/// Everything the window reads and writes. All engine work happens off the main
/// thread; this type only owns state.
@MainActor
@Observable
final class AppState {
    // MARK: Persisted settings

    var libraryPath: String {
        didSet {
            guard libraryPath != oldValue else { return }
            UserDefaults.standard.set(libraryPath, forKey: Self.libraryKey)
            selection = nil
            transcript = nil
            outline = nil
            doctor = nil
            allVideos = []
            briefs = [:]
            briefIDs = []
            for task in briefTasks.values { task.cancel() }
            briefTasks = [:]
            queuedBriefs = []
            writingBriefs = [:]
            briefErrors = [:]
            searchHits = []
            highlightedPassage = nil
            handoff = nil
            Task { await reload() }
        }
    }

    var ytDlpPath: String {
        didSet {
            guard ytDlpPath != oldValue else { return }
            UserDefaults.standard.set(ytDlpPath, forKey: Self.ytDlpKey)
            Task { await loadDoctor() }
        }
    }

    // MARK: Library state

    /// Every saved video. The list filters this in memory as you type.
    var allVideos: [VideoSummary] = []
    var doctor: DoctorPayload?
    var destination: Destination = .inbox {
        didSet { if destination != oldValue { path = [] } }
    }
    /// Video pages pushed over the current destination.
    var path: [String] = []
    var autoBrief: Bool {
        didSet { UserDefaults.standard.set(autoBrief, forKey: "autoBrief") }
    }
    /// Save captions for, and brief, new Inbox uploads without being asked.
    var autoBriefInbox: Bool {
        didSet { UserDefaults.standard.set(autoBriefInbox, forKey: "autoBriefInbox") }
    }

    var searchQuery: String { searchText.trimmingCharacters(in: .whitespacesAndNewlines) }
    var isSearching: Bool { !searchQuery.isEmpty }

    var videos: [VideoSummary] {
        guard isSearching else { return allVideos }
        let words = searchQuery.lowercased().split(separator: " ")
        return allVideos.filter { video in
            let haystack = (video.title + " " + video.channel).lowercased()
            return words.allSatisfy { haystack.contains($0) }
        }
    }

    func isSaved(_ id: String) -> Bool { allVideos.contains { $0.id == id } }
    func savedVideo(_ id: String) -> VideoSummary? { allVideos.first { $0.id == id } }

    /// Reopening the app returns to the video you were reading.
    var selection: String? {
        didSet {
            guard selection != oldValue else { return }
            if let selection {
                UserDefaults.standard.set(selection, forKey: Self.selectionKey)
            } else {
                UserDefaults.standard.removeObject(forKey: Self.selectionKey)
            }
        }
    }

    var transcript: TranscriptPayload?
    var outline: MapPayload?
    var detailTab: DetailTab = .brief
    var highlightedPassage: Int?

    var searchText: String = "" {
        didSet { scheduleSearch() }
    }
    var searchHits: [SearchHit] = []

    var isLoadingList = false
    var isLoadingDetail = false
    private var reloadCount = 0
    var isReloading: Bool { reloadCount > 0 }
    var banner: Banner?

    // MARK: Import state

    var isImporting = false
    var importStopRequested = false
    var importItems: [ImportItem] = []
    var showAddSheet = false
    var addVideoURL = ""
    var showFollowSheet = false
    /// A saved video waiting for remove confirmation.
    var pendingRemoval: String?

    // MARK: Inbox

    /// Followed channel IDs, in the order they were followed.
    var channels: [String] {
        didSet { UserDefaults.standard.set(channels.joined(separator: ","), forKey: Self.channelsKey) }
    }
    var feeds: [String: PublicChannelFeed] = [:]
    var failedFeeds: Set<String> = []
    var isLoadingFeeds = false
    var savingIDs: Set<String> = []

    // MARK: Briefs

    var briefs: [String: Brief] = [:]
    var briefIDs: Set<String> = []
    /// Video ID → when its brief started, for elapsed-time feedback.
    var writingBriefs: [String: Date] = [:]
    var briefErrors: [String: String] = [:]
    private var briefTasks: [String: Task<Void, Never>] = [:]
    /// Videos waiting for a free agent slot, oldest first.
    var queuedBriefs: [String] = []
    private let maxConcurrentBriefs = 2
    /// Empty means the first installed agent.
    var briefAgentChoice: String {
        didSet { UserDefaults.standard.set(briefAgentChoice, forKey: Self.briefAgentKey) }
    }

    // MARK: Agent integration

    var handoff: AgentHandoff?
    var repoHandoff = false
    var cliPath: String {
        didSet {
            guard cliPath != oldValue else { return }
            UserDefaults.standard.set(cliPath, forKey: "agentCLIPath")
            cliDiagnostics = nil
            installedSkills = []
            cliProblem = nil
            Task { await checkAgentIntegration() }
        }
    }
    var cliDiagnostics: CLIDiagnostics?
    var installedSkills: [InstalledSkill] = []
    var cliProblem: String?
    var isCheckingCLI = false
    var isInstallingSkill = false
    private var didStart = false
    private var isStarting = false
    private var pendingEvidenceLink: EvidenceLink?
    private var pendingBrief = false
    private var pendingTab: DetailTab?

    /// Resolved off the main thread: finding the bundled CLI may run
    /// `python3 --version`, which must never block a view update.
    private(set) var cliExecutable: String?

    func refreshCLIExecutable() async {
        let override = cliPath
        let found = await Task.detached(priority: .userInitiated) { CLIIntegration.findExecutable(override: override) }.value
        if cliPath == override { cliExecutable = found }
    }
    var canInstallAgentSkill: Bool {
        cliDiagnostics?.supportsSkillInstall == true && !installedSkills.isEmpty
    }
    var activeLibrary: String {
        let path = libraryPath.trimmingCharacters(in: .whitespacesAndNewlines)
        let environmentPath = ProcessInfo.processInfo.environment["YTMD_DIR"].flatMap { $0.isEmpty ? nil : $0 }
        let resolved = path.isEmpty ? (environmentPath ?? NSHomeDirectory() + "/ytmd") : path
        return URL(fileURLWithPath: (resolved as NSString).expandingTildeInPath).standardizedFileURL.path
    }

    private static let libraryKey = "libraryPath"
    private static let ytDlpKey = "ytDlpPath"
    private static let selectionKey = "selectedVideoID"
    private static let channelsKey = "inboxFollowedChannels"
    private static let briefAgentKey = "briefAgent"
    private var searchTask: Task<Void, Never>?

    init() {
        libraryPath = UserDefaults.standard.string(forKey: Self.libraryKey) ?? ""
        ytDlpPath = UserDefaults.standard.string(forKey: Self.ytDlpKey) ?? ""
        cliPath = UserDefaults.standard.string(forKey: "agentCLIPath") ?? ""
        briefAgentChoice = UserDefaults.standard.string(forKey: Self.briefAgentKey) ?? ""
        autoBrief = UserDefaults.standard.object(forKey: "autoBrief") as? Bool ?? true
        autoBriefInbox = UserDefaults.standard.object(forKey: "autoBriefInbox") as? Bool ?? true
        var seen = Set<String>()
        channels = (UserDefaults.standard.string(forKey: Self.channelsKey) ?? "")
            .split(separator: ",").map(String.init)
            .filter { PublicChannelFeed.validChannelID($0) && seen.insert($0).inserted }
    }

    // MARK: Requests

    private var base: EngineRequest {
        var request = EngineRequest("")
        request = request.with("library", activeLibrary)
        if !ytDlpPath.trimmingCharacters(in: .whitespaces).isEmpty {
            request = request.with("yt_dlp", ytDlpPath)
        }
        return request
    }

    private func request(_ command: String) -> EngineRequest {
        var request = base
        request.command = command
        return request
    }

    // MARK: Loading

    func start() async {
        guard !didStart, !isStarting else { return }
        isStarting = true
        Task { await refreshCLIExecutable() }
        await loadDoctor()
        await loadList()
        if channels.isEmpty && !allVideos.isEmpty { destination = .library }
        #if DEBUG
        // Screenshot routes: -qa.route library|inbox, -qa.search WORDS, -qa.tab transcript.
        let qa = UserDefaults.standard
        if qa.string(forKey: "qa.route") == "library" { destination = .library }
        if let words = qa.string(forKey: "qa.search") { searchText = words }
        if let tab = qa.string(forKey: "qa.tab").flatMap(DetailTab.init(rawValue:)) { pendingTab = tab }
        if let id = qa.string(forKey: "qa.save") {
            Task {
                await refreshFeeds()
                if let video = inboxVideo(id) { await save(video) }
            }
        }
        if let link = qa.string(forKey: "qa.open").flatMap(URL.init(string:)), let parsed = EvidenceLink(url: link) {
            pendingEvidenceLink = parsed
            pendingBrief = !(link.query?.contains("t=") ?? false)
        }
        #endif
        didStart = true
        Task { await refreshFeeds() }
        isStarting = false
        if let link = pendingEvidenceLink {
            pendingEvidenceLink = nil
            await openEvidence(link, brief: pendingBrief)
        }
    }

    func refreshWhenActive() async {
        guard didStart, !isImporting, !isReloading else { return }
        await reload()
    }

    func reload() async {
        reloadCount += 1
        defer { reloadCount -= 1 }
        await loadDoctor()
        await loadList()
        // A title filter must not hide a deep-linked or previously selected video.
        if let selection { await loadDetail(id: selection) }
    }

    func loadDoctor() async {
        let library = activeLibrary
        do {
            let payload: DoctorPayload = try await Engine.shared.call(request("doctor").document)
            guard library == activeLibrary else { return }
            doctor = payload
        } catch {
            guard library == activeLibrary else { return }
            doctor = nil
            report(error, title: "Could not read the library")
        }
    }

    func loadList() async {
        isLoadingList = true
        defer { isLoadingList = false }
        do {
            let library = activeLibrary
            var all: [VideoSummary] = []
            var offset = 0
            while true {
                let payload: ListPayload = try await Engine.shared.call(
                    request("list").with("limit", 100).with("offset", offset).document
                )
                guard library == activeLibrary else { return }
                all.append(contentsOf: payload.videos)
                if payload.videos.count < 100 { break }
                offset += payload.videos.count
            }
            var seen: Set<String> = []
            allVideos = all.filter { seen.insert($0.id).inserted }
            let store = BriefStore(library: library)
            let ids = store.ids()
            var loaded: [String: Brief] = [:]
            for id in ids { loaded[id] = briefs[id] ?? store.load(id) }
            briefIDs = ids
            briefs = loaded
        } catch {
            report(error, title: "Could not list saved videos")
        }
    }

    func select(_ id: String?) async {
        guard let id else {
            selection = nil
            transcript = nil
            outline = nil
            return
        }
        guard selection != id else { return }
        selection = id
        highlightedPassage = nil
        guard isSaved(id) else {
            transcript = nil
            outline = nil
            return
        }
        await loadDetail(id: id)
    }

    func loadDetail(id: String) async {
        isLoadingDetail = true
        let library = activeLibrary
        defer { isLoadingDetail = false }
        do {
            let payload: TranscriptPayload = try await Engine.shared.call(request("transcript").with("video", id).document)
            let map: MapPayload? = try? await Engine.shared.call(request("map").with("video", id).with("limit", 200).document)
            guard selection == id, activeLibrary == library else { return }
            transcript = payload
            outline = map
        } catch {
            guard selection == id, activeLibrary == library else { return }
            transcript = nil
            outline = nil
            report(error, title: "Could not read this video")
        }
    }

    // MARK: Search

    func scheduleSearch(immediate: Bool = false) {
        searchTask?.cancel()
        let text = searchQuery
        guard text.count >= 2 else {
            searchHits = []
            return
        }
        searchTask = Task { [weak self] in
            if !immediate {
                try? await Task.sleep(nanoseconds: 220_000_000)
            }
            guard !Task.isCancelled, let self else { return }
            await self.performSearch()
        }
    }

    func performSearch() async {
        let words = searchQuery
        guard words.count >= 2 else {
            searchHits = []
            return
        }
        let request = request("search")
            .with("query", words)
            .with("limit", 40)
            .with("context", 15)
            .with("match", "all")
        do {
            let payload: SearchPayload = try await Engine.shared.call(request.document)
            guard words == searchQuery else { return }
            searchHits = payload.hits
        } catch let error as EngineErrorBody where error.code == "invalid_query" {
            searchHits = []
        } catch {
            searchHits = []
            report(error, title: "Search failed")
        }
    }

    /// Open a search hit: load its video and highlight the passage.
    func open(hit: SearchHit) async {
        let target = hit.videoId
        path = [target]
        if selection != target {
            selection = target
            await loadDetail(id: target)
        }
        detailTab = .transcript
        if let payload = transcript {
            let match = payload.passages.last(where: { $0.start <= hit.start + 0.001 })
            highlightedPassage = match?.passageIndex
        }
    }

    // MARK: Import

    func importVideo(url: String, language: String?, browser: String?) async {
        let trimmed = url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isImporting else { return }
        isImporting = true
        importStopRequested = false
        importItems = [ImportItem(id: trimmed, title: nil, status: .running, message: "Reading video details…")]
        defer { isImporting = false }

        do {
            let expanded: ExpandPayload = try await Engine.shared.call(
                request("expand").with("url", trimmed).with("limit", 25).with("cookies_from_browser", browser).document
            )
            importItems = expanded.entries.map { entry in
                ImportItem(id: entry.id, title: entry.title, status: .waiting, message: nil)
            }
            var stopReason: String?
            for entry in expanded.entries {
                if importStopRequested || stopReason != nil {
                    update(entry.id) {
                        $0.status = .skipped
                        $0.message = stopReason ?? "Stopped by you; no request made."
                    }
                    continue
                }
                update(entry.id) { $0.status = .running; $0.message = nil }
                do {
                    let saved: SavedVideo = try await Engine.shared.call(
                        request("add")
                            .with("url", entry.url)
                            .with("lang", language)
                            .with("cookies_from_browser", browser)
                            .document
                    )
                    update(entry.id) {
                        $0.title = saved.title
                        $0.status = saved.status == "existing" ? .existing : .saved
                        $0.message = nil
                    }
                } catch {
                    let message = (error as? EngineErrorBody)?.message ?? error.localizedDescription
                    update(entry.id) { $0.status = .failed; $0.message = message }
                    if let code = (error as? EngineErrorBody)?.code, ["rate_limited", "interrupted"].contains(code) {
                        stopReason = "Batch stopped after \(code); no request made."
                    }
                }
            }
            let saved = importItems.filter { $0.status == .saved }.count
            let existing = importItems.filter { $0.status == .existing }.count
            let failed = importItems.filter { $0.status == .failed }.count
            let skipped = importItems.filter { $0.status == .skipped }.count
            await loadDoctor()
            await loadList()
            if failed == 0 && skipped == 0 {
                banner = Banner(
                    kind: .success,
                    title: saved > 0 ? "Saved \(saved) video\(saved == 1 ? "" : "s")" : "Already saved",
                    message: existing > 0 && saved == 0 ? "\(existing) video\(existing == 1 ? " was" : "s were") already in the library." : "Captions are stored locally and ready to read."
                )
                if let first = importItems.first(where: { $0.status == .saved || $0.status == .existing })?.id {
                    if autoBrief, brief(for: first) == nil { writeBrief(for: first) }
                    open(first)
                }
                showAddSheet = false
            } else if failed == 0 {
                banner = Banner(kind: .info, title: "Import stopped", message: "\(saved) saved, \(existing) already saved, \(skipped) not attempted. Saved captions are preserved.")
            } else {
                banner = Banner(
                    kind: .error,
                    title: failed == 1 ? "One video could not be saved" : "\(failed) videos could not be saved",
                    message: importItems.first(where: { $0.status == .failed })?.message ?? "See the import list for details."
                )
            }
        } catch {
            report(error, title: "Import failed")
            importItems = []
        }
    }

    func importCaptionsFile(videoID: String, title: String?, language: String?) async {
        guard !isImporting else { return }
        let confirmation = NSAlert()
        confirmation.messageText = "Replace the saved captions?"
        confirmation.informativeText = "This replaces the saved track for \(title ?? videoID) and regenerates its Markdown. The previous captions cannot be recovered from the app."
        confirmation.alertStyle = .warning
        let keep = confirmation.addButton(withTitle: "Keep Saved Captions")
        keep.keyEquivalent = "\r"
        let replace = confirmation.addButton(withTitle: "Choose Replacement…")
        replace.hasDestructiveAction = true
        guard confirmation.runModal() == .alertSecondButtonReturn else { return }
        let panel = NSOpenPanel()
        panel.title = "Choose captions to import"
        panel.message = "VTT, JSON3, or SRT. User-supplied captions are not publisher provenance."
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.allowedContentTypes = []
        guard panel.runModal() == .OK, let url = panel.url else { return }

        isImporting = true
        defer { isImporting = false }
        do {
            let saved: SavedVideo = try await Engine.shared.call(
                request("import_captions")
                    .with("path", url.path)
                    .with("video", videoID)
                    .with("title", title)
                    .with("lang", language)
                    .with("force", true)
                    .document
            )
            await loadDoctor()
            await loadList()
            selection = saved.id
            highlightedPassage = nil
            await loadDetail(id: saved.id)
            banner = Banner(
                kind: .success,
                title: "Imported \(saved.title)",
                message: "User-supplied captions; not publisher provenance."
            )
        } catch {
            report(error, title: "Could not import that file")
        }
    }

    private func update(_ id: String, _ change: (inout ImportItem) -> Void) {
        guard let index = importItems.firstIndex(where: { $0.id == id }) else { return }
        change(&importItems[index])
    }

    // MARK: Inbox

    /// Uploads from the last seven days across followed channels, newest first.
    var inboxVideos: [InboxVideo] {
        let now = Date()
        return PublicChannelFeed.recent(Array(feeds.values), since: now.addingTimeInterval(-7 * 86_400), now: now)
    }

    func uploads(for channel: String) -> [InboxVideo] {
        feeds[channel]?.videos.sorted { $0.published > $1.published } ?? []
    }

    func channelName(_ id: String) -> String { feeds[id]?.title ?? "Channel" }

    func refreshFeeds() async {
        let ids = channels
        guard !ids.isEmpty, !isLoadingFeeds else { return }
        isLoadingFeeds = true
        defer { isLoadingFeeds = false }
        await withTaskGroup(of: (String, PublicChannelFeed?).self) { group in
            for id in ids { group.addTask { (id, try? await PublicChannelFeed.fetch(id)) } }
            for await (id, feed) in group {
                guard channels.contains(id) else { continue }
                if let feed { feeds[id] = feed; failedFeeds.remove(id) } else { failedFeeds.insert(id) }
            }
        }
        autoBriefNewUploads()
    }

    /// Accepts a channel ID, a /channel/ link, an @handle, or any video link.
    func follow(_ input: String) async throws {
        let id = try await PublicChannelFeed.resolveChannel(input)
        guard !channels.contains(id) else { throw InboxFeedError.alreadyFollowing }
        guard channels.count < PublicChannelFeed.maximumChannels else { throw InboxFeedError.tooMany }
        let feed = try await PublicChannelFeed.fetch(id)
        channels.append(id)
        feeds[id] = feed
        failedFeeds.remove(id)
    }

    func follow(ids: [String]) async {
        let additions = ids.filter { !channels.contains($0) }.prefix(PublicChannelFeed.maximumChannels - channels.count)
        channels.append(contentsOf: additions)
        await refreshFeeds()
    }

    func unfollow(_ id: String) {
        channels.removeAll { $0 == id }
        feeds[id] = nil
        failedFeeds.remove(id)
        if destination == .channel(id) { destination = .inbox }
    }

    /// One-click save from the Inbox: captions are fetched, then a brief is
    /// written in the background. No sheet, no form.
    func save(_ video: InboxVideo, quietly: Bool = false) async {
        guard !savingIDs.contains(video.id), !isSaved(video.id) else { return }
        savingIDs.insert(video.id)
        defer { savingIDs.remove(video.id) }
        do {
            let _: SavedVideo = try await Engine.shared.call(request("add").with("url", video.url.absoluteString).document)
            await loadList()
            await loadDoctor()
            if autoBrief { writeBrief(for: video.id) }
            if selection == video.id { await loadDetail(id: video.id) }
        } catch {
            if !quietly { report(error, title: "Couldn’t save “\(video.title)”") }
        }
    }

    // MARK: Briefs

    var briefAgent: BriefAgent? { BriefAgent(rawValue: briefAgentChoice) }
    var resolvedBriefAgent: BriefAgent? { BriefAgent.resolve(preferred: briefAgent)?.0 }

    func brief(for id: String) -> Brief? { briefs[id] }

    func isWritingBrief(_ id: String) -> Bool { writingBriefs[id] != nil }

    func inboxVideo(_ id: String) -> InboxVideo? {
        for feed in feeds.values { if let video = feed.videos.first(where: { $0.id == id }) { return video } }
        return nil
    }

    /// Show a video page: its brief by default, or a transcript position.
    func open(_ id: String, tab: DetailTab = .brief, at seconds: Double? = nil) {
        searchText = ""
        detailTab = tab
        path = [id]
        Task {
            await select(id)
            if let seconds { jumpTo(seconds: seconds) }
        }
    }

    /// Writes (or rewrites) a brief with the user's own agent. Runs in the
    /// background; several can run at once.
    func writeBrief(for id: String) {
        guard writingBriefs[id] == nil, !queuedBriefs.contains(id) else { return }
        briefErrors[id] = nil
        queuedBriefs.append(id)
        drainBriefQueue()
    }

    /// Starts queued briefs while there are free agent slots. If no agent is
    /// installed, every queued video gets the same explanation instead of
    /// waiting forever.
    private func drainBriefQueue() {
        while writingBriefs.count < maxConcurrentBriefs, let id = queuedBriefs.first {
            queuedBriefs.removeFirst()
            guard let (agent, executable) = BriefAgent.resolve(preferred: briefAgent) else {
                let message = BriefError.noAgent.localizedDescription
                briefErrors[id] = message
                for queued in queuedBriefs { briefErrors[queued] = message }
                queuedBriefs = []
                return
            }
            startBrief(id, agent: agent, executable: executable)
        }
    }

    private func startBrief(_ id: String, agent: BriefAgent, executable: String) {
        writingBriefs[id] = Date()
        let library = activeLibrary
        let request = request("transcript").with("video", id).document
        briefTasks[id] = Task { [weak self] in
            var result: Result<Brief, Error>
            do {
                let payload: TranscriptPayload = try await Engine.shared.call(request)
                let source = BriefSource(
                    videoID: id,
                    title: payload.video.title,
                    channel: payload.video.channel,
                    duration: payload.video.durationS,
                    chapters: payload.video.chapters.map { ($0.start, $0.title) },
                    passages: payload.passages.map { .init(start: $0.start, text: $0.text) }
                )
                let brief = try await BriefWriter.write(source: source, agent: agent, executable: executable)
                try BriefStore(library: library).save(brief)
                result = .success(brief)
            } catch {
                result = .failure(error)
            }
            guard let self else { return }
            // A library switch already cleared the slots; don't touch the new library's state.
            guard self.activeLibrary == library else { return }
            switch result {
            case .success(let brief):
                self.briefs[id] = brief
                self.briefIDs.insert(id)
            case .failure(IntegrationError.cancelled):
                break
            case .failure(let error):
                self.briefErrors[id] = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            }
            self.writingBriefs[id] = nil
            self.briefTasks[id] = nil
            self.drainBriefQueue()
        }
    }

    /// Queue briefs for every saved video that doesn't have one.
    func writeMissingBriefs() {
        for video in allVideos where briefs[video.id] == nil && writingBriefs[video.id] == nil {
            writeBrief(for: video.id)
        }
    }

    var missingBriefCount: Int { allVideos.filter { briefs[$0.id] == nil }.count }

    func cancelBrief(for id: String) {
        queuedBriefs.removeAll { $0 == id }
        briefTasks[id]?.cancel()
    }

    func isQueued(_ id: String) -> Bool { queuedBriefs.contains(id) }

    // MARK: Agent handoff and evidence navigation

    func prepareHandoff(scope: EvidenceScope = .video, forRepo: Bool = false) {
        repoHandoff = forRepo
        guard let video = transcript?.video else { return }
        handoff = AgentHandoff(source: HandoffSource(id: video.id, title: video.title), scope: scope, library: activeLibrary)
    }

    func copyEvidenceLink(_ passage: Passage) {
        guard let id = transcript?.video.id, let link = EvidenceLink(videoID: id, seconds: passage.start) else { return }
        copy(link.url.absoluteString)
        banner = Banner(kind: .success, title: "Local evidence link copied", message: "Opens this saved passage in ytmd for Mac. It does not share your captions.")
    }

    func receiveEvidenceURL(_ url: URL) {
        guard let link = EvidenceLink(url: url) else {
            banner = Banner(kind: .error, title: "Invalid evidence link", message: "Use ytmd://video/VIDEO_ID?t=SECONDS. Links can only open saved videos in the current library.")
            return
        }
        // Without a timestamp, a link opens the video's brief.
        let brief = !(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.contains { $0.name == "t" } ?? false)
        if !didStart {
            pendingEvidenceLink = link
            pendingBrief = brief
        } else {
            Task { await openEvidence(link, brief: brief) }
        }
    }

    private func openEvidence(_ link: EvidenceLink, brief: Bool = false) async {
        path = [link.videoID]
        selection = link.videoID
        highlightedPassage = nil
        await loadDetail(id: link.videoID)
        guard selection == link.videoID, transcript?.video.id == link.videoID else { return }
        if let tab = pendingTab {
            pendingTab = nil
            detailTab = tab
            if tab == .transcript { jumpTo(seconds: link.seconds) }
        } else if brief {
            detailTab = .brief
        } else {
            jumpTo(seconds: link.seconds)
        }
    }

    func jumpTo(seconds: Double) {
        if isPlayerVisible, let id = playerVideoID, id == transcript?.video.id {
            seek(to: seconds)
            return
        }
        detailTab = .transcript
        highlightedPassage = transcript?.passages.last(where: { $0.start <= seconds + 0.001 })?.passageIndex ?? transcript?.passages.first?.passageIndex
    }

    func checkAgentIntegration() async {
        guard !isCheckingCLI else { return }
        await refreshCLIExecutable()
        isCheckingCLI = true
        cliProblem = nil
        installedSkills = []
        let chosenPath = cliPath
        defer {
            isCheckingCLI = false
            if cliPath != chosenPath { Task { await checkAgentIntegration() } }
        }
        guard let executable = cliExecutable else {
            cliDiagnostics = nil
            cliProblem = IntegrationError.missingCLI.localizedDescription
            return
        }
        do {
            let diagnostics = try await CLIIntegration.diagnose(executable: executable)
            guard cliPath == chosenPath else { return }
            cliDiagnostics = diagnostics
            if diagnostics.supportsSkillInstall {
                do {
                    let skills = try await CLIIntegration.skillStatus(executable: executable)
                    guard cliPath == chosenPath else { return }
                    installedSkills = skills
                } catch {
                    guard cliPath == chosenPath else { return }
                    cliProblem = error.localizedDescription
                }
            }
        } catch {
            guard cliPath == chosenPath else { return }
            cliDiagnostics = nil
            cliProblem = error.localizedDescription
        }
    }

    func installAgentSkill(target: AgentTarget) async {
        guard !isInstallingSkill, canInstallAgentSkill, let executable = cliExecutable else { return }
        isInstallingSkill = true
        cliProblem = nil
        defer { isInstallingSkill = false }
        do {
            try await CLIIntegration.installSkill(executable: executable, target: target, library: activeLibrary)
            installedSkills = try await CLIIntegration.skillStatus(executable: executable)
            banner = Banner(kind: .success, title: "Agent skill installed", message: "Restart \(target.label) to discover the skill. The CLI and library were not replaced.")
        } catch {
            cliProblem = error.localizedDescription
        }
    }

    func chooseCLIExecutable() {
        let panel = NSOpenPanel()
        panel.title = "Choose the headless ytmd CLI"
        panel.message = "Choose the CLI executable, not ytmd.app. Nothing will be installed or updated."
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        cliPath = url.path
    }

    // MARK: Copy and export

    func copyMarkdown(videoID: String) async {
        do {
            let payload: MarkdownPayload = try await Engine.shared.call(request("markdown").with("video", videoID).document)
            copy(payload.markdown)
            banner = Banner(kind: .success, title: "Markdown copied", message: "Front matter, chapters, and timestamped transcript.")
        } catch {
            report(error, title: "Could not build Markdown")
        }
    }

    func copyTranscript() {
        guard let transcript else { return }
        let text = transcript.passages
            .map { "[\(Format.timestamp($0.start))] \($0.text)" }
            .joined(separator: "\n\n")
        copy(text)
        banner = Banner(kind: .success, title: "Transcript copied", message: "\(transcript.passages.count) timestamped passages.")
    }

    func copyPassage(_ passage: Passage) {
        copy(passage.text)
        banner = Banner(kind: .success, title: "Passage copied", message: "From \(Format.timestamp(passage.start)).")
    }

    func copyCitation(_ passage: Passage, title: String) {
        copy("\(passage.text)\n\n\(title) — \(Format.timestamp(passage.start))\n\(passage.url)")
        banner = Banner(kind: .success, title: "Quote copied", message: "Passage, title, and timestamp link.")
    }

    func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    func exportAll() async {
        let confirmation = NSAlert()
        confirmation.messageText = "Regenerate all Markdown exports?"
        confirmation.informativeText = "This rewrites generated Markdown in \(activeLibrary) from the canonical SQLite captions. Manual edits to those exports will be replaced; saved captions will not change."
        confirmation.addButton(withTitle: "Cancel")
        confirmation.addButton(withTitle: "Regenerate Exports")
        guard confirmation.runModal() == .alertSecondButtonReturn else { return }
        do {
            let payload: ExportPayload = try await Engine.shared.call(request("export_all").document)
            banner = Banner(kind: .success, title: "Exported \(payload.count) Markdown files", message: payload.directory)
        } catch {
            report(error, title: "Export failed")
        }
    }

    func remove(videoID: String, title: String) async {
        do {
            let payload: RemovePayload = try await Engine.shared.call(
                request("remove").with("video", videoID).with("force", true).document
            )
            if selection == payload.id {
                selection = nil
                transcript = nil
                outline = nil
            }
            BriefStore(library: activeLibrary).remove(payload.id)
            briefs[payload.id] = nil
            briefIDs.remove(payload.id)
            await loadDoctor()
            await loadList()
            banner = Banner(kind: .success, title: "Removed from the library", message: title)
        } catch {
            report(error, title: "Could not remove that video")
        }
    }

    func reveal(_ path: String) {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    }

    // MARK: Errors

    private func report(_ error: Error, title: String) {
        if let body = error as? EngineErrorBody {
            banner = Banner(kind: .error, title: title, message: body.message, code: body.code, command: body.suggestedCommand)
        } else {
            banner = Banner(kind: .error, title: title, message: error.localizedDescription)
        }
    }

    func chooseLibraryFolder() {
        let panel = NSOpenPanel()
        panel.title = "Choose a ytmd library folder"
        panel.message = "The folder holding ytmd.db and its generated Markdown."
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        if !libraryPath.isEmpty {
            panel.directoryURL = URL(fileURLWithPath: libraryPath)
        } else {
            panel.directoryURL = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("ytmd")
        }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        libraryPath = url.path
    }

    func chooseYtDlpBinary() {
        let panel = NSOpenPanel()
        panel.title = "Choose the yt-dlp executable"
        panel.message = "Leave empty to search PATH, /opt/homebrew/bin, and /usr/local/bin."
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        if !ytDlpPath.isEmpty {
            panel.directoryURL = URL(fileURLWithPath: ytDlpPath).deletingLastPathComponent()
        }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        ytDlpPath = url.path
    }

    // MARK: Digest

    /// Most new uploads saved and briefed per feed refresh, so a burst of
    /// uploads never floods the agent.
    private static let autoBriefBatch = 6

    /// When `autoBriefInbox` is on, saves and briefs this week's unsaved Inbox
    /// uploads, oldest first, through `save(_:)`, which queues the brief.
    func autoBriefNewUploads() {
        guard autoBriefInbox, autoBrief, resolvedBriefAgent != nil else { return }
        var attempted = Self.autoAttempted
        let batch = inboxVideos.reversed()
            .filter { !isSaved($0.id) && !savingIDs.contains($0.id) && !attempted.contains($0.id) }
            .prefix(Self.autoBriefBatch)
        guard !batch.isEmpty else { return }
        // Remember before trying: a video without captions or one you removed
        // is never retried automatically, and never blocks newer uploads.
        for video in batch { attempted.insert(video.id) }
        Self.autoAttempted = attempted
        Task {
            for video in batch { await save(video, quietly: true) }
        }
    }

    /// Video IDs the Inbox has already tried to save on its own. Bounded.
    private static var autoAttempted: Set<String> {
        get { Set(UserDefaults.standard.stringArray(forKey: "autoBriefAttempted") ?? []) }
        set { UserDefaults.standard.set(Array(newValue.sorted().suffix(500)), forKey: "autoBriefAttempted") }
    }

    /// Inbox uploads whose brief says they are worth watching or skimming.
    var inboxWorthCount: Int {
        inboxVideos.filter { Digest.isWorthYourTime(brief(for: $0.id)) }.count
    }

    // MARK: Player

    /// The video whose playhead is tracked. Kept when the player is hidden so
    /// returning to the page resumes where it was.
    var playerVideoID: String?
    /// Player views on screen; layout changes can briefly show two.
    private var attachedPlayers = 0
    var isPlayerVisible: Bool { attachedPlayers > 0 }
    /// Seconds into the video, reported by the embedded player about four times a second.
    var playhead: Double = 0
    var isPlaying = false
    /// The next request for the player. The player clears it once applied.
    var playerCommand: PlayerCommand?

    func attachPlayer(_ videoID: String) {
        if playerVideoID != videoID {
            playerVideoID = videoID
            playhead = 0
            isPlaying = false
            playerCommand = nil
        }
        attachedPlayers += 1
    }

    func detachPlayer() {
        attachedPlayers = max(0, attachedPlayers - 1)
        if !isPlayerVisible { isPlaying = false }
    }

    /// Seeks the in-app player and, by default, plays from there. The player
    /// lives on the brief, so other views return to it.
    func seek(to seconds: Double, play: Bool = true) {
        detailTab = .brief
        // From the transcript tab the player is off screen; it resumes here when shown.
        if !isPlayerVisible, let id = transcript?.video.id { playerVideoID = id }
        playhead = seconds
        playerCommand = PlayerCommand(action: .seek(seconds, play: play))
    }

    func togglePlayback() {
        guard isPlayerVisible else { return }
        playerCommand = PlayerCommand(action: .toggle)
    }
}
