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

/// The one button a banner can carry.
enum BannerAction: Equatable {
    case openSettings
    case setUpAgents

    var label: String {
        switch self {
        case .openSettings: return "Open Settings…"
        case .setUpAgents: return "Set Up…"
        }
    }
}

struct Banner: Identifiable, Equatable {
    let id = UUID()
    var kind: BannerKind
    var title: String
    var message: String
    var action: BannerAction?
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
            for task in briefTasks.values { task.task.cancel() }
            briefTasks = [:]
            queuedBriefs = []
            requestedStyles = [:]
            writingBriefs = [:]
            briefWriterNames = [:]
            checkingQuotes = []
            briefErrors = [:]
            saveErrors = [:]
            for run in askRuns.values { run.task?.cancel() }
            askRuns = [:]
            askThreads = [:]
            askErrors = [:]
            searchHits = []
            searchGeneration += 1
            highlightedPassage = nil
            // Pages pushed for the old library may not exist in the new one.
            path = []
            savesWaiting = []
            didLoadLibrary = false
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
    var allVideos: [VideoSummary] = [] {
        didSet { savedByID = Dictionary(allVideos.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first }) }
    }
    /// Index over `allVideos`, so rows check "saved?" without a linear scan.
    private var savedByID: [String: VideoSummary] = [:]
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

    func isSaved(_ id: String) -> Bool { savedByID[id] != nil }
    func savedVideo(_ id: String) -> VideoSummary? { savedByID[id] }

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
    var showSetupSheet = false
    /// A saved video waiting for remove confirmation.
    var pendingRemoval: String?

    // MARK: Inbox

    /// Followed channel IDs, in the order they were followed.
    var channels: [String] {
        didSet { UserDefaults.standard.set(channels.joined(separator: ","), forKey: Self.channelsKey) }
    }
    var feeds: [String: PublicChannelFeed] = [:] {
        didSet { updateInboxVideos() }
    }
    var failedFeeds: Set<String> = []
    var isLoadingFeeds = false
    /// When feeds were last fetched, so returning to the app can check again.
    private var lastFeedRefresh: Date?
    /// Channel ID → title from the last successful fetch, so the sidebar can
    /// name channels while offline.
    private var channelTitles: [String: String] {
        didSet { UserDefaults.standard.set(channelTitles, forKey: Self.channelTitlesKey) }
    }
    /// Saves running now (video ID → start), at most `maxConcurrentSaves`.
    private(set) var savesRunning: [String: Date] = [:]
    /// Saves waiting for a slot, oldest first.
    private(set) var savesWaiting: [String] = []
    private var saveSlotWaiters: [CheckedContinuation<Void, Never>] = []
    /// Four saves at once, two after a rate limit until a save succeeds.
    private var maxConcurrentSaves: Int { saveRateLimitStrikes > 0 ? 2 : 4 }
    /// Rate limits since the last successful save; sets the cooldown length.
    private var saveRateLimitStrikes = 0
    /// After a rate limit, saves fail without contacting YouTube until then.
    private var saveCooldownUntil: Date?
    /// Why the last save of a video failed, in one sentence.
    var saveErrors: [String: String] = [:]
    var savingIDs: Set<String> { Set(savesRunning.keys).union(savesWaiting) }

    // MARK: Briefs

    var briefs: [String: Brief] = [:]
    var briefIDs: Set<String> = []
    /// Video ID → when its brief started, for elapsed-time feedback.
    var writingBriefs: [String: Date] = [:]
    /// Briefs whose reply is in and whose quotes are being checked.
    private(set) var checkingQuotes: Set<String> = []
    private func markCheckingQuotes(_ id: String) { checkingQuotes.insert(id) }
    /// Who is writing each running brief ("ChatGPT", "Claude", …).
    private(set) var briefWriterNames: [String: String] = [:]
    var briefErrors: [String: String] = [:]
    /// The running brief per video. The token tells a finished task whether
    /// its slot still belongs to it after a cancel and a rewrite.
    private var briefTasks: [String: (token: UUID, task: Task<Void, Never>)] = [:]
    /// Videos waiting for a free agent slot, oldest first.
    var queuedBriefs: [String] = []
    private let maxConcurrentBriefs = 3

    // MARK: Ask (state; behaviour in AppState+Ask.swift)

    /// Questions and answers per video, loaded from `chats/` when a video opens.
    var askThreads: [String: AskThread] = [:]
    /// Videos whose saved questions are being read from disk.
    var askLoading: Set<String> = []
    /// Videos whose saved questions couldn't be read or set aside; asking is
    /// blocked so a new answer can't overwrite them.
    var askUnsafe: Set<String> = []
    /// Videos being removed; nothing may write a brief or answer for them.
    var removingIDs: Set<String> = []
    /// The question being answered per video.
    var askRuns: [String: AskRun] = [:]
    var askErrors: [String: String] = [:]
    /// Set by ⌘L; the Ask field takes focus and clears it.
    var askFocusPending = false
    /// Empty means Automatic: an installed agent, else a saved API key.
    /// Otherwise a `BriefAgent` or `BriefAPIProvider` raw value.
    var briefAgentChoice: String {
        didSet {
            UserDefaults.standard.set(briefAgentChoice, forKey: Self.briefAgentKey)
            updateResolvedBriefWriter()
            if resolvedBriefWriter != nil { clearNoWriterErrors() }
            autoBriefNewUploads()
        }
    }
    /// The style new briefs are written in. Changing it never rewrites old
    /// briefs; each brief records the style it used.
    var briefStyle: BriefStyle {
        didSet {
            guard briefStyle != oldValue else { return }
            BriefStylePreferences.save(briefStyle)
        }
    }
    /// Video ID → the style a queued or running brief was asked in: the
    /// default at the moment it was queued.
    private var requestedStyles: [String: BriefStyle] = [:]
    /// First-launch setup: shown once, re-opened from Settings → Briefs.
    var showOnboarding = false
    var onboardingDone: Bool {
        didSet { UserDefaults.standard.set(onboardingDone, forKey: Self.onboardingKey) }
    }
    /// Providers with a key in the Keychain. Cached so views never query the
    /// Keychain while drawing; the keys themselves are read only to send a brief.
    private(set) var savedAPIKeys: Set<BriefAPIProvider> = [] {
        didSet { updateResolvedBriefWriter() }
    }
    /// Cached sign-in state of the ChatGPT and Claude CLIs. Checked when the
    /// app starts or becomes active, when Settings opens, and after a brief
    /// fails as signed out; never before each brief.
    private(set) var subscriptionStatus: [SubscriptionService: SubscriptionStatus] = [:] {
        didSet { updateResolvedBriefWriter() }
    }
    private(set) var isCheckingSubscriptions = false

    // MARK: Agent integration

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
    private var didStart = false
    private var isStarting = false
    private var pendingEvidenceLink: EvidenceLink?
    private var pendingBrief = false
    private var pendingTab: DetailTab?

    /// Resolved off the main thread: finding the bundled CLI may run
    /// `python3 --version`, which must never block a view update.
    private(set) var cliExecutable: String?
    /// A ytmd command outside the app bundle and a skill an agent can read:
    /// only then can a copied agent request work.
    private(set) var agentHandoffReady = false

    func refreshCLIExecutable() async {
        let override = cliPath
        let (found, skill) = await Task.detached(priority: .userInitiated) {
            (CLIIntegration.findExecutable(override: override), BundledCLI.skillInstalled(home: SetupCLI.home))
        }.value
        guard cliPath == override else { return }
        cliExecutable = found
        agentHandoffReady = found.map { !BundledCLI.isBundled($0) } == true && skill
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
    private static let channelTitlesKey = "inboxChannelTitles"
    private static let onboardingKey = "onboardingDone"
    private var searchTask: Task<Void, Never>?
    /// Bumped for every new search and library switch; older results are dropped.
    private var searchGeneration = 0
    /// The words `searchHits` were found for.
    private(set) var searchHitsQuery = ""

    init() {
        libraryPath = UserDefaults.standard.string(forKey: Self.libraryKey) ?? ""
        ytDlpPath = UserDefaults.standard.string(forKey: Self.ytDlpKey) ?? ""
        cliPath = UserDefaults.standard.string(forKey: "agentCLIPath") ?? ""
        briefAgentChoice = UserDefaults.standard.string(forKey: Self.briefAgentKey) ?? ""
        briefStyle = BriefStylePreferences.load()
        onboardingDone = UserDefaults.standard.bool(forKey: Self.onboardingKey)
        channelTitles = UserDefaults.standard.dictionary(forKey: Self.channelTitlesKey) as? [String: String] ?? [:]
        autoBrief = UserDefaults.standard.object(forKey: "autoBrief") as? Bool ?? true
        autoBriefInbox = UserDefaults.standard.object(forKey: "autoBriefInbox") as? Bool ?? true
        var seen = Set<String>()
        channels = (UserDefaults.standard.string(forKey: Self.channelsKey) ?? "")
            .split(separator: ",").map(String.init)
            .filter { PublicChannelFeed.validChannelID($0) && seen.insert($0).inserted }
        updateResolvedBriefWriter()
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

    func request(_ command: String) -> EngineRequest {
        var request = base
        request.command = command
        return request
    }

    // MARK: Loading

    func start() async {
        guard !didStart, !isStarting else { return }
        isStarting = true
        Task { await refreshCLIExecutable() }
        Task { await refreshSubscriptions() }
        Task { await refreshSavedAPIKeys() }
        // Feeds and the doctor (whose `yt-dlp --version` also warms a cold
        // yt-dlp, so the first save isn't slow) run beside the library list.
        Task { await refreshFeeds() }
        Task { await loadDoctor() }
        await loadList()
        if channels.isEmpty && !allVideos.isEmpty { destination = .library }
        // Reopen the video you were reading, if it is still in this library.
        if path.isEmpty, let last = UserDefaults.standard.string(forKey: Self.selectionKey), isSaved(last) {
            open(last)
        }
        // People upgrading with channels or videos already set up skip it.
        if !onboardingDone {
            if channels.isEmpty && allVideos.isEmpty { showOnboarding = true } else { onboardingDone = true }
        }
        #if DEBUG
        // Screenshot routes: -qa.route library|inbox, -qa.search WORDS, -qa.tab transcript.
        let qa = UserDefaults.standard
        if qa.string(forKey: "qa.route") == "library" { destination = .library }
        if let words = qa.string(forKey: "qa.search") { searchText = words }
        if let tab = qa.string(forKey: "qa.tab").flatMap(DetailTab.init(rawValue:)) { pendingTab = tab }
        // `-qa.onboarding 1` opens first-launch setup for screenshots.
        if qa.bool(forKey: "qa.onboarding") { showOnboarding = true }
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
        isStarting = false
        if let link = pendingEvidenceLink {
            pendingEvidenceLink = nil
            await openEvidence(link, brief: pendingBrief)
        }
    }

    func refreshWhenActive() async {
        Task { await refreshSubscriptions() }
        updateResolvedBriefWriter()
        guard didStart, !isImporting, !isReloading else { return }
        await reload()
        if let last = lastFeedRefresh, Date().timeIntervalSince(last) > 30 * 60 { await refreshFeeds() }
    }

    /// ⌘R: the library and new uploads from followed channels.
    func refreshAll() async {
        async let library: Void = reload()
        async let uploads: Void = refreshFeeds()
        _ = await (library, uploads)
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

    /// Incremented by each `loadList`; an older call's result is dropped.
    private var listGeneration = 0
    /// The current library's list and brief index have been read at least once.
    private(set) var didLoadLibrary = false

    func loadList() async {
        listGeneration += 1
        let generation = listGeneration
        isLoadingList = true
        defer { if generation == listGeneration { isLoadingList = false } }
        do {
            let library = activeLibrary
            var all: [VideoSummary] = []
            var offset = 0
            while true {
                let payload: ListPayload = try await Engine.shared.call(
                    request("list").with("limit", 100).with("offset", offset).document
                )
                guard library == activeLibrary, generation == listGeneration else { return }
                all.append(contentsOf: payload.videos)
                if payload.videos.count < 100 { break }
                offset += payload.videos.count
            }
            var seen: Set<String> = []
            allVideos = all.filter { seen.insert($0.id).inserted }
            // Brief files are read off the main thread; known briefs are reused.
            let known = briefs
            let (ids, loaded) = await Task.detached(priority: .userInitiated) {
                let store = BriefStore(library: library)
                let ids = store.ids()
                var loaded: [String: Brief] = [:]
                for id in ids { loaded[id] = known[id] ?? store.load(id) }
                return (ids, loaded)
            }.value
            guard library == activeLibrary, generation == listGeneration else { return }
            // Briefs finished while the files were read stay.
            briefIDs = ids.union(briefs.keys)
            briefs = loaded.merging(briefs) { _, current in current }
            if !didLoadLibrary {
                didLoadLibrary = true
                // Feeds may have arrived first; their saves waited for this.
                autoBriefNewUploads()
            }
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
            loadAskThread(id)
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
        searchGeneration += 1
        let text = searchQuery
        // Hits for the previous words must not show under the new ones.
        if text != searchHitsQuery { searchHits = [] }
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
        let generation = searchGeneration
        let library = activeLibrary
        // Only the newest search in the current library may change the hits.
        func current() -> Bool { generation == searchGeneration && library == activeLibrary && words == searchQuery }
        let request = request("search")
            .with("query", words)
            .with("limit", 40)
            .with("context", 15)
            .with("match", "all")
        do {
            let payload: SearchPayload = try await Engine.shared.call(request.document)
            guard current() else { return }
            searchHits = payload.hits
            searchHitsQuery = words
        } catch let error as EngineErrorBody where error.code == "invalid_query" {
            guard current() else { return }
            searchHits = []
        } catch {
            guard current() else { return }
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
                if let cooldown = saveCooldownError() {
                    stopReason = cooldown.message
                    update(entry.id) { $0.status = .skipped; $0.message = cooldown.message }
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
                        if code == "rate_limited" { startSaveCooldown() }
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
            // Every video this import saved gets a brief, whatever happened to the rest.
            if autoBrief {
                for item in importItems where item.status == .saved { writeBriefIfMissing(item.id) }
            }
            if failed == 0 && skipped == 0 {
                banner = Banner(
                    kind: .success,
                    title: saved > 0 ? "Saved \(saved) video\(saved == 1 ? "" : "s")" : "Already saved",
                    message: existing > 0 && saved == 0 ? "\(existing) video\(existing == 1 ? " was" : "s were") already in the library." : "Captions are stored locally and ready to read."
                )
                if let first = importItems.first(where: { $0.status == .saved || $0.status == .existing })?.id {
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

    private func update(_ id: String, _ change: (inout ImportItem) -> Void) {
        guard let index = importItems.firstIndex(where: { $0.id == id }) else { return }
        change(&importItems[index])
    }

    // MARK: Inbox

    /// Uploads from the last seven days across followed channels, newest
    /// first. Recomputed when feeds change, not on every view update.
    private(set) var inboxVideos: [InboxVideo] = []

    private func updateInboxVideos() {
        let now = Date()
        let recent = PublicChannelFeed.recent(Array(feeds.values), since: now.addingTimeInterval(-7 * 86_400), now: now)
        if recent != inboxVideos { inboxVideos = recent }
    }

    func uploads(for channel: String) -> [InboxVideo] {
        feeds[channel]?.videos.sorted { $0.published > $1.published } ?? []
    }

    func channelName(_ id: String) -> String { feeds[id]?.title ?? channelTitles[id] ?? "Channel" }

    /// Every followed feed failed: almost always no connection.
    var allFeedsFailed: Bool { !channels.isEmpty && failedFeeds.isSuperset(of: channels) }

    private func remember(_ feed: PublicChannelFeed) {
        if !feed.title.isEmpty, channelTitles[feed.id] != feed.title { channelTitles[feed.id] = feed.title }
    }

    func refreshFeeds() async {
        let ids = channels
        guard !ids.isEmpty, !isLoadingFeeds else { return }
        isLoadingFeeds = true
        defer { isLoadingFeeds = false }
        await withTaskGroup(of: (String, PublicChannelFeed?).self) { group in
            let ytDlp = resolvedYtDlpForFeeds()
            for id in ids { group.addTask { (id, await Self.fetchFeed(id, ytDlp: ytDlp)) } }
            for await (id, feed) in group {
                guard channels.contains(id) else { continue }
                if let feed {
                    feeds[id] = feed
                    failedFeeds.remove(id)
                    remember(feed)
                } else {
                    failedFeeds.insert(id)
                }
            }
        }
        lastFeedRefresh = Date()
        autoBriefNewUploads()
    }

    /// yt-dlp for the feed fallback: the configured path, else the one the
    /// engine found (Homebrew/PATH or the bundled copy).
    private func resolvedYtDlpForFeeds() -> String? {
        let configured = ytDlpPath.trimmingCharacters(in: .whitespaces)
        if !configured.isEmpty { return configured }
        if let found = doctor?.ytDlpPath, !found.isEmpty { return found }
        let bundled = Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/yt-dlp/yt-dlp").path
        return FileManager.default.isExecutableFile(atPath: bundled) ? bundled : nil
    }

    /// The channel's RSS feed, or, when YouTube's feed endpoint fails (it
    /// returns 404/503 for hours at a time), yt-dlp's listing of its uploads.
    nonisolated private static func fetchFeed(_ id: String, ytDlp: String?) async -> PublicChannelFeed? {
        if let feed = try? await PublicChannelFeed.fetch(id) { return feed }
        guard let ytDlp, !Task.isCancelled,
              let result = try? await CommandRunner.run(
                executable: ytDlp, arguments: PublicChannelFeed.listingArguments(id),
                environment: BriefAgent.environment(), timeout: 25, outputLimit: 4_000_000),
              result.status == 0 else { return nil }
        return try? PublicChannelFeed.parseListing(result.stdout, channelID: id)
    }

    /// Accepts a channel ID, a /channel/ link, an @handle, or any video link.
    func follow(_ input: String) async throws {
        let id = try await PublicChannelFeed.resolveChannel(input)
        guard !channels.contains(id) else { throw InboxFeedError.alreadyFollowing }
        guard channels.count < PublicChannelFeed.maximumChannels else { throw InboxFeedError.tooMany }
        guard let feed = await Self.fetchFeed(id, ytDlp: resolvedYtDlpForFeeds()) else { throw InboxFeedError.unavailable }
        // The sheet may have been cancelled, or another follow finished, meanwhile.
        try Task.checkCancellation()
        guard !channels.contains(id) else { throw InboxFeedError.alreadyFollowing }
        guard channels.count < PublicChannelFeed.maximumChannels else { throw InboxFeedError.tooMany }
        channels.append(id)
        feeds[id] = feed
        failedFeeds.remove(id)
        remember(feed)
        // The first follow should produce verdicts now, not at the next refresh.
        autoBriefNewUploads()
    }

    func unfollow(_ id: String) {
        channels.removeAll { $0 == id }
        feeds[id] = nil
        failedFeeds.remove(id)
        channelTitles[id] = nil
        if destination == .channel(id) { destination = .inbox }
    }

    /// One-click save from the Inbox: captions are fetched, then a brief is
    /// queued in the background. Up to `maxConcurrentSaves` run at once, and
    /// a save never waits for a brief. Returns the failure, if any.
    @discardableResult
    func save(_ video: InboxVideo, quietly: Bool = false) async -> Error? {
        let id = video.id
        guard !savingIDs.contains(id), !isSaved(id) else { return nil }
        saveErrors[id] = nil
        // A queued save belongs to the library it was asked for in.
        let library = activeLibrary
        savesWaiting.append(id)
        while !(savesRunning.count < maxConcurrentSaves && savesWaiting.first == id) {
            await withCheckedContinuation { saveSlotWaiters.append($0) }
            // A library switch empties the queue; this save was for the old one.
            guard library == activeLibrary, savesWaiting.contains(id) else { wakeSaveWaiters(); return nil }
        }
        savesWaiting.removeFirst()
        if let cooldown = saveCooldownError() {
            wakeSaveWaiters()
            saveErrors[id] = cooldown.message
            if !quietly { report(cooldown, title: "Couldn’t save “\(video.title)”") }
            return cooldown
        }
        savesRunning[id] = Date()
        wakeSaveWaiters()
        defer {
            savesRunning[id] = nil
            wakeSaveWaiters()
        }
        let startedAt = Date()
        do {
            let saved: SavedVideo = try await Engine.shared.call(request("add").with("url", video.url.absoluteString).document)
            // Only a real fetch that started after the latest pause proves
            // YouTube is answering again; an older or cached result doesn't.
            if saved.status == "saved", saveCooldownUntil.map({ startedAt >= $0 }) ?? true {
                saveRateLimitStrikes = 0
                saveCooldownUntil = nil
            }
            guard library == activeLibrary else { return nil }
            await loadList()
            guard library == activeLibrary else { return nil }
            // Never spend a brief on a video that already has one.
            if autoBrief, saved.status == "saved" || brief(for: id) == nil { writeBriefIfMissing(id) }
            if selection == id { await loadDetail(id: id) }
            return nil
        } catch {
            if (error as? EngineErrorBody)?.code == "rate_limited" { startSaveCooldown() }
            saveErrors[id] = VideoStage.oneSentence(error.localizedDescription)
            if !quietly { report(error, title: "Couldn’t save “\(video.title)”") }
            return error
        }
    }

    /// 60 s after the first rate limit, doubling up to 15 minutes.
    private func startSaveCooldown() {
        let seconds = min(60 * pow(2, Double(saveRateLimitStrikes)), 15 * 60)
        saveRateLimitStrikes += 1
        let until = Date().addingTimeInterval(seconds)
        if saveCooldownUntil.map({ $0 < until }) ?? true { saveCooldownUntil = until }
    }

    private func saveCooldownError() -> EngineErrorBody? {
        guard let until = saveCooldownUntil, until > Date() else { return nil }
        let minutes = max(1, Int((until.timeIntervalSinceNow / 60).rounded(.up)))
        let wait = minutes == 1 ? "a minute" : "\(minutes) minutes"
        return EngineErrorBody(code: "rate_limited", message: "YouTube asked ytmd to slow down. Try again in \(wait).", next: nil)
    }

    private func wakeSaveWaiters() {
        let waiters = saveSlotWaiters
        saveSlotWaiters = []
        for waiter in waiters { waiter.resume() }
    }

    /// The row selected in a focused digest list, so ⌘S works from the Inbox.
    var selectedDigestRow: String?

    /// ⌘S: save the open feed video, or else the selected Inbox row.
    var saveableVideo: InboxVideo? {
        guard let id = path.last ?? selectedDigestRow, !isSaved(id), !savingIDs.contains(id) else { return nil }
        return inboxVideo(id)
    }

    // MARK: Briefs

    var briefWriterChoice: BriefWriterChoice { BriefWriterChoice(briefAgentChoice) }
    /// The agent or API that will write the next brief, or nil if none can.
    /// Cached: resolving looks for executables on disk, which view bodies
    /// must not do on every update.
    private(set) var resolvedBriefWriter: BriefBackend?

    /// What "Automatic" would pick now, for the Settings label.
    private(set) var automaticBriefWriter: BriefBackend?

    private func updateResolvedBriefWriter() {
        let resolve = { (choice: BriefWriterChoice) in
            BriefBackend.resolve(choice, hasKey: { self.savedAPIKeys.contains($0) }, status: { self.subscriptionStatus[$0] })
        }
        let resolved = resolve(briefWriterChoice)
        if resolved != resolvedBriefWriter { resolvedBriefWriter = resolved }
        let automatic = briefWriterChoice == .automatic ? resolved : resolve(.automatic)
        if automatic != automaticBriefWriter { automaticBriefWriter = automatic }
    }

    /// Which providers have a key, read off the main thread.
    func refreshSavedAPIKeys() async {
        let found = await Task.detached(priority: .userInitiated) {
            Set(BriefAPIProvider.allCases.filter(APIKeyStore.hasKey))
        }.value
        if found != savedAPIKeys { savedAPIKeys = found }
        autoBriefNewUploads()
    }

    func refreshSubscriptions() async {
        guard !isCheckingSubscriptions else { return }
        isCheckingSubscriptions = true
        defer { isCheckingSubscriptions = false }
        subscriptionStatus = await SubscriptionCheck.checkAll()
        if subscriptionStatus.values.contains(where: \.isSignedIn) {
            let stale = SubscriptionService.allCases.map { BriefError.signedOut($0).localizedDescription }
            briefErrors = briefErrors.filter { !stale.contains($0.value) }
            clearNoWriterErrors()
        }
    }

    /// Opens the CLI's own subscription login in Terminal. ytmd never sees
    /// the tokens; status is checked again when the app becomes active.
    func signIn(_ service: SubscriptionService) {
        guard let executable = service.agent.executable() else {
            NSWorkspace.shared.open(service.installURL)
            return
        }
        do {
            NSWorkspace.shared.open(try SubscriptionLogin.commandFile(service, executable: executable))
        } catch {
            report(error, title: "Couldn’t open \(service.name) sign-in")
        }
    }

    /// Keychain writes run off the main thread (macOS may show a prompt);
    /// the UI changes only after the Keychain confirms.
    func saveAPIKey(_ key: String, for provider: BriefAPIProvider) {
        Task { [weak self] in
            let saved = await Task.detached { Result { try APIKeyStore.save(key, for: provider) } }.value
            guard let self else { return }
            switch saved {
            case .success:
                self.savedAPIKeys.insert(provider)
                self.clearNoWriterErrors()
                // The Inbox should start filling in now, not at the next refresh.
                self.autoBriefNewUploads()
            case .failure(let error):
                self.report(error, title: "Couldn’t save the key")
            }
        }
    }

    func removeAPIKey(for provider: BriefAPIProvider) {
        Task { [weak self] in
            let removed = await Task.detached { Result { try APIKeyStore.remove(provider) } }.value
            guard let self else { return }
            switch removed {
            case .success: self.savedAPIKeys.remove(provider)
            case .failure(let error): self.report(error, title: "Couldn’t remove the key")
            }
        }
    }

    /// The Keychain item is gone, so stop saying a key is saved.
    func forgetAPIKey(_ provider: BriefAPIProvider) {
        savedAPIKeys.remove(provider)
    }

    /// Once a writer exists, "nothing can write briefs" is no longer true.
    private func clearNoWriterErrors() {
        let stale = BriefError.noAgent.localizedDescription
        briefErrors = briefErrors.filter { $0.value != stale }
    }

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
    /// background; several can run at once. Uses the default style as it is
    /// now, even if it changes while the brief waits.
    /// Queues a brief only when none is saved, queued or being written.
    /// Automatic paths use this; Rewrite uses `writeBrief(for:)`.
    func writeBriefIfMissing(_ id: String) {
        guard briefs[id] == nil, !briefIDs.contains(id) else { return }
        writeBrief(for: id)
    }

    func writeBrief(for id: String) {
        guard writingBriefs[id] == nil, !queuedBriefs.contains(id) else { return }
        briefErrors[id] = nil
        requestedStyles[id] = briefStyle
        queuedBriefs.append(id)
        drainBriefQueue()
    }

    /// The style a queued or running brief for this video is being written in.
    func pendingStyle(for id: String) -> BriefStyle { requestedStyles[id] ?? briefStyle }

    /// Starts queued briefs while there are free agent slots. If no agent is
    /// installed, every queued video gets the same explanation instead of
    /// waiting forever.
    private func drainBriefQueue() {
        while writingBriefs.count < maxConcurrentBriefs, let id = queuedBriefs.first {
            queuedBriefs.removeFirst()
            guard let writer = resolvedBriefWriter else {
                let message = BriefError.noAgent.localizedDescription
                for queued in [id] + queuedBriefs {
                    briefErrors[queued] = message
                    requestedStyles[queued] = nil
                }
                queuedBriefs = []
                return
            }
            startBrief(id, writer: writer, style: requestedStyles[id] ?? briefStyle)
        }
    }

    private func startBrief(_ id: String, writer: BriefBackend, style: BriefStyle) {
        writingBriefs[id] = Date()
        briefWriterNames[id] = writer.label
        let library = activeLibrary
        let request = request("transcript").with("video", id).document
        let token = UUID()
        let checking: @Sendable () async -> Void = { [weak self] in await self?.markCheckingQuotes(id) }
        let task = Task { [weak self] in
            var result: Result<Brief, Error>
            do {
                let payload: TranscriptPayload = try await Engine.shared.call(request)
                let brief = try await BriefWriter.write(source: payload.briefSource, with: Self.promptWriter(for: writer), style: style, checking: checking)
                // Stopped, replaced, or the video removed while the reply came
                // in: write nothing. Checked on the main actor, where Stop and
                // Remove run, right before the file is written.
                let stillWanted = await MainActor.run { [weak self] in
                    !Task.isCancelled && self?.activeLibrary == library && self?.briefTasks[id]?.token == token
                        && self?.removingIDs.contains(id) == false
                }
                guard stillWanted else { throw IntegrationError.cancelled }
                try await Task.detached(priority: .userInitiated) { try BriefStore(library: library).save(brief) }.value
                result = .success(brief)
            } catch {
                result = .failure(error)
            }
            guard let self else { return }
            self.checkingQuotes.remove(id)
            // A library switch (or a newer brief for this video) owns the slot now.
            guard self.activeLibrary == library, self.briefTasks[id]?.token == token else { return }
            switch result {
            case .success(let brief):
                self.briefs[id] = brief
                self.briefIDs.insert(id)
            case .failure(IntegrationError.cancelled):
                break
            case .failure(let error as APIKeyStore.ReadError):
                if error.isMissing { self.forgetAPIKey(error.provider) }
                self.briefErrors[id] = error.localizedDescription
            case .failure(let error):
                if case BriefError.signedOut = error { Task { await self.refreshSubscriptions() } }
                self.briefErrors[id] = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            }
            self.writingBriefs[id] = nil
            self.briefWriterNames[id] = nil
            self.briefTasks[id] = nil
            self.requestedStyles[id] = nil
            self.drainBriefQueue()
        }
        briefTasks[id] = (token, task)
    }

    /// The writer ready to run: an API key is read here, off the main thread,
    /// because macOS may ask for Keychain access.
    nonisolated static func promptWriter(for backend: BriefBackend) async throws -> PromptWriter {
        switch backend {
        case .agent(let agent, let executable):
            return .agent(agent, executable: executable)
        case .api(let provider):
            let key = try await Task.detached(priority: .userInitiated) { try APIKeyStore.readKey(provider) }.value
            return .api(provider, key: key)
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
        stoppedBriefs.insert(id)
        if queuedBriefs.contains(id) { requestedStyles[id] = nil }
        queuedBriefs.removeAll { $0 == id }
        briefTasks[id]?.task.cancel()
    }

    func isQueued(_ id: String) -> Bool { queuedBriefs.contains(id) }

    /// The one thing happening to a video now, for its row and page; nil
    /// when nothing is.
    func stage(for id: String) -> VideoStage? {
        if let started = savesRunning[id] { return .gettingCaptions(since: started) }
        if let ahead = savesWaiting.firstIndex(of: id) { return .waitingToSave(ahead: ahead) }
        if checkingQuotes.contains(id) { return .checkingQuotes }
        if let started = writingBriefs[id] {
            return .writingBrief(writer: briefWriterNames[id] ?? resolvedBriefWriter?.label ?? "the writer", since: started)
        }
        if let ahead = queuedBriefs.firstIndex(of: id) { return .queuedForBrief(ahead: ahead) }
        if let error = saveErrors[id] { return .failed(error) }
        return nil
    }

    /// "Saving 2 · Briefing 3 · 4 queued" for the sidebar footer.
    var activitySummary: String? {
        VideoStage.summary(saving: savesRunning.count, briefing: writingBriefs.count, queued: savesWaiting.count + queuedBriefs.count)
    }

    // MARK: Agent request and evidence navigation

    /// Copies a request for the user's own agent that cites this video. The
    /// app never runs the agent; the request carries IDs, not captions.
    func copyAgentRequest() {
        guard let video = transcript?.video else { return }
        let handoff = AgentHandoff(videoID: video.id, library: activeLibrary)
        copy(handoff.prompt(executable: cliExecutable ?? "ytmd"))
        banner = Banner(kind: .success, title: "Request copied", message: "Paste it into your coding agent.")
    }

    func copyEvidenceLink(_ passage: Passage) {
        guard let id = transcript?.video.id, let link = EvidenceLink(videoID: id, seconds: passage.start) else { return }
        copy(link.url.absoluteString)
        banner = Banner(kind: .success, title: "Link copied", message: "Opens this moment in ytmd on this Mac. It doesn’t share your captions.")
    }

    func receiveEvidenceURL(_ url: URL) {
        guard let link = EvidenceLink(url: url) else {
            banner = Banner(kind: .error, title: "That link isn’t for a saved video", message: "ytmd links open videos saved in this library.")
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

    // MARK: Copy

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

    func remove(videoID: String, title: String) async {
        // A brief or answer finishing later must not bring the video's files back.
        removingIDs.insert(videoID)
        defer { removingIDs.remove(videoID) }
        cancelBrief(for: videoID)
        cancelAsk(for: videoID)
        // Everything below belongs to the library the video was removed from,
        // even if the user switches libraries while the engine works.
        let library = activeLibrary
        do {
            let payload: RemovePayload = try await Engine.shared.call(
                request("remove").with("video", videoID).with("force", true).document
            )
            let id = payload.id
            await Task.detached {
                BriefStore(library: library).remove(id)
                try? AskStore(library: library).remove(id)
            }.value
            guard activeLibrary == library else { return }
            if selection == id {
                selection = nil
                transcript = nil
                outline = nil
            }
            askThreads[id] = nil
            askUnsafe.remove(id)
            briefs[id] = nil
            briefIDs.remove(id)
            await loadDoctor()
            await loadList()
            banner = Banner(kind: .success, title: "Removed from the library", message: title)
        } catch {
            guard activeLibrary == library else { return }
            report(error, title: "Could not remove that video")
        }
    }

    // MARK: Errors

    private func report(_ error: Error, title: String) {
        if let body = error as? EngineErrorBody, body.code == "missing_dependency" {
            banner = Banner(kind: .error, title: "yt-dlp isn’t available", message: "ytmd needs it to read captions.", action: .openSettings)
        } else {
            banner = Banner(kind: .error, title: title, message: error.localizedDescription)
        }
    }

    func chooseLibraryFolder() {
        let panel = NSOpenPanel()
        panel.title = "Choose a ytmd library folder"
        panel.message = "The folder holding your saved captions and briefs."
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
        panel.message = "Without a choice, ytmd uses yt-dlp from PATH, /opt/homebrew/bin or /usr/local/bin, then its own bundled copy."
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
    /// Uploads in an automatic batch that hasn't reached them yet.
    private var pendingAutoSaves: Set<String> = []
    /// Briefs you stopped; automatic briefing leaves them alone this launch.
    private var stoppedBriefs: Set<String> = []

    /// Engine failures that will not change on retry, so the Inbox stops trying.
    private static let finalSaveFailures: Set<String> = [
        "captions_unavailable", "not_found", "video_unavailable", "unavailable",
        "invalid_captions", "invalid_video", "authentication_required",
    ]

    /// When `autoBriefInbox` is on, saves and briefs this week's unsaved Inbox
    /// uploads, oldest first, through `save(_:)`, which queues the brief.
    /// Saved uploads whose brief hasn't been tried this launch are queued too,
    /// so a network blip never leaves a row without a verdict for good.
    func autoBriefNewUploads() {
        // Until the library and its briefs are loaded, "not saved" and "no
        // brief" can't be told apart from "not loaded yet".
        guard autoBriefInbox, autoBrief, resolvedBriefWriter != nil, didLoadLibrary else { return }
        let attempted = Self.autoAttempted
        let recent = inboxVideos.reversed()
        for video in recent where isSaved(video.id) && briefs[video.id] == nil && briefErrors[video.id] == nil
            && writingBriefs[video.id] == nil && !queuedBriefs.contains(video.id) && !stoppedBriefs.contains(video.id)
            && attempted.contains(video.id) {
            writeBriefIfMissing(video.id)
        }
        let batch = recent
            .filter { !isSaved($0.id) && !savingIDs.contains($0.id) && !pendingAutoSaves.contains($0.id) && !attempted.contains($0.id) }
            .prefix(Self.autoBriefBatch)
        guard !batch.isEmpty else { return }
        for video in batch { pendingAutoSaves.insert(video.id) }
        // Each save is its own task; `save` runs up to four at once.
        for video in batch {
            Task {
                let error = await save(video, quietly: true)
                pendingAutoSaves.remove(video.id)
                // Remembered once saved (so removing it later sticks) or when
                // the video itself can't be saved; a temporary failure retries
                // at the next refresh.
                if error == nil || (error as? EngineErrorBody).map({ Self.finalSaveFailures.contains($0.code) }) == true {
                    Self.autoAttempted.insert(video.id)
                }
            }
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
