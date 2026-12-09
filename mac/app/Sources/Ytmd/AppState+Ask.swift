import Foundation
import YtmdIntegration

/// A question being answered: what it is, how far it got, and the answer
/// text streamed so far (Claude Code only).
struct AskRun {
    enum Phase: Equatable {
        /// Choosing the passages to send.
        case reading
        /// Waiting for the writer.
        case asking
    }

    let token = UUID()
    let question: String
    let writer: String
    let started = Date()
    var phase: Phase = .reading
    var partial = ""
    var task: Task<Void, Never>?
}

extension TranscriptPayload {
    var briefSource: BriefSource {
        BriefSource(
            videoID: video.id,
            title: video.title,
            channel: video.channel,
            duration: video.durationS,
            chapters: video.chapters.map { ($0.start, $0.title) },
            passages: passages.map { .init(start: $0.start, text: $0.text) }
        )
    }
}

extension AppState {
    func askThread(for id: String) -> AskThread { askThreads[id] ?? AskThread(videoID: id) }

    /// Reads the saved questions for a video once per launch, off the main
    /// thread. If the file can't be read or set aside, asking is blocked for
    /// this video so a new answer never replaces history it couldn't load.
    func loadAskThread(_ id: String) {
        guard askThreads[id] == nil, !askLoading.contains(id) else { return }
        askLoading.insert(id)
        let library = activeLibrary
        Task { [weak self] in
            let loaded = await Task.detached { Result { try AskStore(library: library).load(id) } }.value
            guard let self, self.activeLibrary == library else { return }
            self.askLoading.remove(id)
            switch loaded {
            case .success(let thread):
                self.askThreads[id] = thread
            case .failure(let error):
                self.askUnsafe.insert(id)
                self.askErrors[id] = "Your earlier questions couldn’t be read, so new ones won’t be saved over them: \(error.localizedDescription)"
            }
        }
    }

    /// Answers a question about the open video from its transcript, with the
    /// same writer as briefs. One question at a time per video.
    func ask(_ question: String, about id: String) {
        let question = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty, askRuns[id] == nil, !askUnsafe.contains(id), !askLoading.contains(id),
              !removingIDs.contains(id), let payload = transcript, payload.video.id == id else { return }
        askErrors[id] = nil
        guard let backend = resolvedBriefWriter else {
            askErrors[id] = AppState.noAskWriter
            return
        }
        let library = activeLibrary
        let source = payload.briefSource
        let history = askThread(for: id).exchanges
        let searchRequest = request("search")
        var run = AskRun(question: question, writer: backend.label)
        let token = run.token
        run.task = Task { [weak self] in
            var result: Result<AskExchange, Error>
            do {
                let hits = AskWriter.fitsWhole(source) ? [] : await Self.searchHits(for: question, video: id, request: searchRequest)
                let context = AskWriter.context(for: source, hits: hits)
                let writer = try await Self.promptWriter(for: backend)
                await MainActor.run { self?.updateAsk(id, token: token) { $0.phase = .asking } }
                let answer = try await AskWriter.ask(question, source: source, context: context, history: history, with: writer) { partial in
                    // Ticks run as separate tasks in no set order; the
                    // answer only grows, so a shorter partial is stale.
                    Task { @MainActor in self?.updateAsk(id, token: token) { if partial.count >= $0.partial.count { $0.partial = partial } } }
                }
                let exchange = AskExchange(question: question, answer: answer, agent: backend.label, createdAt: Date(), seconds: nil)
                result = .success(exchange)
            } catch {
                result = .failure(error)
            }
            guard let self, !Task.isCancelled, self.activeLibrary == library, self.askRuns[id]?.token == token,
                  !self.removingIDs.contains(id) else { return }
            let started = self.askRuns[id]?.started ?? Date()
            self.askRuns[id] = nil
            switch result {
            case .success(var exchange):
                exchange.seconds = Date().timeIntervalSince(started)
                var thread = self.askThread(for: id)
                thread.exchanges.append(exchange)
                self.askThreads[id] = thread
                Task { [weak self] in
                    let saved = await Task.detached { Result { try AskStore(library: library).save(thread) } }.value
                    if case .failure(let error) = saved, let self, self.activeLibrary == library {
                        self.askErrors[id] = "The answer couldn’t be saved: \(error.localizedDescription)"
                    }
                }
            case .failure(IntegrationError.cancelled):
                break
            case .failure(let error as APIKeyStore.ReadError):
                if error.isMissing { self.forgetAPIKey(error.provider) }
                self.askErrors[id] = error.localizedDescription
            case .failure(let error):
                if case BriefError.signedOut = error { Task { await self.refreshSubscriptions() } }
                self.askErrors[id] = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            }
        }
        askRuns[id] = run
    }

    func cancelAsk(for id: String) {
        askRuns[id]?.task?.cancel()
        askRuns[id] = nil
    }

    /// Clears the saved questions for a video.
    func clearAsk(for id: String) {
        cancelAsk(for: id)
        askErrors[id] = nil
        let library = activeLibrary
        Task { [weak self] in
            let removed = await Task.detached { Result { try AskStore(library: library).remove(id) } }.value
            guard let self, self.activeLibrary == library else { return }
            switch removed {
            case .success:
                self.askThreads[id] = AskThread(videoID: id)
                self.askUnsafe.remove(id)
            case .failure(let error):
                self.askErrors[id] = "The questions couldn’t be cleared: \(error.localizedDescription)"
            }
        }
    }

    static let noAskWriter = "Sign in with ChatGPT or Claude in Settings to ask about videos."

    private func updateAsk(_ id: String, token: UUID, _ change: (inout AskRun) -> Void) {
        guard var run = askRuns[id], run.token == token else { return }
        change(&run)
        askRuns[id] = run
    }

    /// Starts of the passages in this video that best match the question, from
    /// the engine's full-text search (any word, best first).
    nonisolated private static func searchHits(for question: String, video: String, request: EngineRequest) async -> [Double] {
        let terms = AskWriter.searchTerms(question)
        guard !terms.isEmpty else { return [] }
        let document = request
            .with("query", terms.joined(separator: " "))
            .with("video", video)
            .with("match", "any")
            .with("limit", 24)
            .with("context", 0)
            .document
        let payload: SearchPayload? = try? await Engine.shared.call(document)
        return payload?.hits.map(\.start) ?? []
    }
}
