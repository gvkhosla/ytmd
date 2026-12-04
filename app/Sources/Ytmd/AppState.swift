import AppKit
import Foundation
import Observation
import SwiftUI

/// What the sidebar search field is searching.
enum SearchScope: String, CaseIterable, Identifiable {
    case titles
    case transcripts
    case thisVideo

    var id: String { rawValue }

    var label: String {
        switch self {
        case .titles: return "Titles"
        case .transcripts: return "Transcripts"
        case .thisVideo: return "This Video"
        }
    }
}

enum DetailTab: String, CaseIterable, Identifiable {
    case transcript
    case outline
    case info

    var id: String { rawValue }
    var label: String { rawValue.capitalized }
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

        var label: String {
            switch self {
            case .waiting: return "Waiting"
            case .running: return "Saving"
            case .saved: return "Saved"
            case .existing: return "Already saved"
            case .failed: return "Failed"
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

    var videos: [VideoSummary] = []
    var doctor: DoctorPayload?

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
    var detailTab: DetailTab = .transcript
    var highlightedPassage: Int?

    var searchText: String = "" {
        didSet { scheduleSearch() }
    }
    var searchScope: SearchScope = .titles {
        didSet {
            guard searchScope != oldValue else { return }
            scheduleSearch(immediate: true)
        }
    }
    var searchHits: [SearchHit] = []

    var isLoadingList = false
    var isLoadingDetail = false
    var banner: Banner?

    // MARK: Import state

    var isImporting = false
    var importItems: [ImportItem] = []
    var showAddSheet = false
    var addVideoURL = ""
    var showingInbox = true

    private static let libraryKey = "libraryPath"
    private static let ytDlpKey = "ytDlpPath"
    private static let selectionKey = "selectedVideoID"
    private var searchTask: Task<Void, Never>?

    init() {
        libraryPath = UserDefaults.standard.string(forKey: Self.libraryKey) ?? ""
        ytDlpPath = UserDefaults.standard.string(forKey: Self.ytDlpKey) ?? ""
    }

    // MARK: Requests

    private var base: EngineRequest {
        var request = EngineRequest("")
        if !libraryPath.trimmingCharacters(in: .whitespaces).isEmpty {
            request = request.with("library", libraryPath)
        }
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
        await loadDoctor()
        await loadList()
        // Restore the last video read, but only if it is still in this library.
        if let stored = UserDefaults.standard.string(forKey: Self.selectionKey),
           videos.contains(where: { $0.id == stored }) {
            selection = stored
        }
        await reload()
    }

    func reload() async {
        await loadDoctor()
        await loadList()
        if let selection, videos.contains(where: { $0.id == selection }) {
            await loadDetail(id: selection)
        } else if selection != nil {
            self.selection = nil
            transcript = nil
            outline = nil
        }
    }

    func loadDoctor() async {
        do {
            doctor = try await Engine.shared.call(request("doctor").document)
        } catch {
            report(error, title: "Could not read the library")
        }
    }

    func loadList() async {
        isLoadingList = true
        defer { isLoadingList = false }
        let filter = searchScope == .titles ? searchText.trimmingCharacters(in: .whitespaces) : ""
        do {
            let payload: ListPayload = try await Engine.shared.call(
                request("list").with("query", filter.isEmpty ? nil : filter).with("limit", 100).document
            )
            videos = payload.videos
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
        showingInbox = false
        guard selection != id else { return }
        selection = id
        highlightedPassage = nil
        await loadDetail(id: id)
    }

    func loadDetail(id: String) async {
        isLoadingDetail = true
        defer { isLoadingDetail = false }
        do {
            let payload: TranscriptPayload = try await Engine.shared.call(request("transcript").with("video", id).document)
            transcript = payload
            outline = try? await Engine.shared.call(request("map").with("video", id).with("limit", 200).document)
        } catch {
            transcript = nil
            outline = nil
            report(error, title: "Could not read this video")
        }
    }

    // MARK: Search

    func scheduleSearch(immediate: Bool = false) {
        searchTask?.cancel()
        let scope = searchScope
        let text = searchText
        searchTask = Task { [weak self] in
            if !immediate {
                try? await Task.sleep(nanoseconds: 220_000_000)
            }
            guard !Task.isCancelled, let self else { return }
            if scope == .titles {
                await self.loadList()
            } else if text.trimmingCharacters(in: .whitespaces).count < 2 {
                self.searchHits = []
            } else {
                await self.performSearch()
            }
        }
    }

    func performSearch() async {
        let words = searchText.trimmingCharacters(in: .whitespaces)
        guard words.count >= 2 else {
            searchHits = []
            return
        }
        var request = request("search")
            .with("query", words)
            .with("limit", 60)
            .with("context", 15)
            .with("match", "all")
        if searchScope == .thisVideo {
            guard let selection else {
                searchHits = []
                return
            }
            request = request.with("video", selection)
        }
        do {
            let payload: SearchPayload = try await Engine.shared.call(request.document)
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
        showingInbox = false
        let target = hit.videoId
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
        guard !trimmed.isEmpty else { return }
        isImporting = true
        importItems = [ImportItem(id: trimmed, title: nil, status: .running, message: "Reading video details…")]
        defer { isImporting = false }

        do {
            let expanded: ExpandPayload = try await Engine.shared.call(
                request("expand").with("url", trimmed).with("limit", 25).with("cookies_from_browser", browser).document
            )
            importItems = expanded.entries.map { entry in
                ImportItem(id: entry.id, title: entry.title, status: .waiting, message: nil)
            }
            for entry in expanded.entries {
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
                }
            }
            let saved = importItems.filter { $0.status == .saved }.count
            let existing = importItems.filter { $0.status == .existing }.count
            let failed = importItems.filter { $0.status == .failed }.count
            await loadDoctor()
            await loadList()
            if failed == 0 {
                banner = Banner(
                    kind: .success,
                    title: saved > 0 ? "Saved \(saved) video\(saved == 1 ? "" : "s")" : "Already saved",
                    message: existing > 0 && saved == 0 ? "\(existing) video\(existing == 1 ? " was" : "s were") already in the library." : "Captions are stored locally and ready to read."
                )
                if let first = importItems.first(where: { $0.status == .saved || $0.status == .existing })?.id {
                    await select(first)
                }
                showAddSheet = false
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
        let panel = NSOpenPanel()
        panel.title = "Choose captions to import"
        panel.message = "VTT, JSON3, or SRT. User-supplied captions are not publisher provenance."
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.allowedContentTypes = []
        guard panel.runModal() == .OK, let url = panel.url else { return }

        let confirmation = NSAlert()
        confirmation.messageText = "Replace the saved captions?"
        confirmation.informativeText = "This replaces the current captions and generated Markdown for this video."
        let cancel = confirmation.addButton(withTitle: "Keep Current Captions")
        cancel.keyEquivalent = "\r"
        let replace = confirmation.addButton(withTitle: "Replace Captions")
        replace.hasDestructiveAction = true
        guard confirmation.runModal() == .alertSecondButtonReturn else { return }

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
            await select(saved.id)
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
}
