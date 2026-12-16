import Foundation

/// Fetches the now-playing JSON document at a URL.
nonisolated protocol NowPlayingDocumentFetching: Sendable {
    func document(at url: URL) async throws -> NowPlayingDocument
}

nonisolated struct URLSessionNowPlayingDocumentFetcher: NowPlayingDocumentFetching {
    let session: URLSession

    init(session: URLSession = .shared) {
        self.session = session
    }

    func document(at url: URL) async throws -> NowPlayingDocument {
        let (data, response) = try await session.data(from: url)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw URLError(.badServerResponse)
        }
        return try JSONDecoder().decode(NowPlayingDocument.self, from: data)
    }
}

/// Follows the selected channel's now-playing source.
///
/// - `select` starts the Server-Sent Events subscription. A nil URL does nothing.
/// - While playing, the JSON document is polled every 10 s, but only after the subscription has failed or ended.
/// - `playbackChanged(to: .stopped)` and `stop()` cancel both and do not restart them.
@MainActor
final class NowPlayingController {
    typealias Sleep = @Sendable (Duration) async throws -> Void

    static let pollInterval: Duration = .seconds(10)

    /// The merged now-playing fields for the selected channel, or nil.
    private(set) var metadata: NowPlayingMetadata?

    private let transport: any NowPlayingEventTransport
    private let fetcher: any NowPlayingDocumentFetching
    private let sleep: Sleep

    private var nowPlayingURL: URL?
    private var isPlaying = false
    private var subscriptionEnded = false
    private var subscriptionTask: Task<Void, Never>?
    private var pollTask: Task<Void, Never>?

    init(
        transport: any NowPlayingEventTransport = URLSessionNowPlayingEventTransport(),
        fetcher: any NowPlayingDocumentFetching = URLSessionNowPlayingDocumentFetcher(),
        sleep: @escaping Sleep = { try await Task.sleep(for: $0) }
    ) {
        self.transport = transport
        self.fetcher = fetcher
        self.sleep = sleep
    }

    /// Starts following `url` (the channel's nowPlayingUrl), replacing any earlier source. A nil URL stops.
    func select(nowPlayingURL url: URL?) {
        cancelWork()
        metadata = nil
        nowPlayingURL = url
        guard let url else { return }

        let eventsURL = NowPlayingDocument.eventsURL(base: NowPlayingDocument.base(ofNowPlayingURL: url))
        let transport = self.transport
        subscriptionTask = Task { [weak self] in
            do {
                let payloads = try await NowPlayingEventStream.payloads(eventsURL: eventsURL, transport: transport)
                for try await payload in payloads {
                    guard let self, !Task.isCancelled else { return }
                    if let document = try? JSONDecoder().decode(NowPlayingDocument.self, from: payload) {
                        self.apply(document)
                    }
                }
            } catch {
                // A failed subscription falls through to polling while playing.
            }
            guard let self, !Task.isCancelled else { return }
            self.subscriptionDidEnd()
        }
    }

    /// Playback moved to `state`. `.stopped` tears everything down; `.playing` enables polling once the subscription has ended.
    func playbackChanged(to state: ChannelViewingPlaybackState) {
        guard nowPlayingURL != nil else { return }
        if state == .stopped {
            stop()
            return
        }
        isPlaying = state == .playing
        updatePolling()
    }

    /// Cancels the subscription and the poll and clears the selected source.
    func stop() {
        cancelWork()
        metadata = nil
        nowPlayingURL = nil
    }

    private func cancelWork() {
        subscriptionTask?.cancel()
        subscriptionTask = nil
        pollTask?.cancel()
        pollTask = nil
        subscriptionEnded = false
        isPlaying = false
    }

    private func subscriptionDidEnd() {
        subscriptionTask = nil
        subscriptionEnded = true
        updatePolling()
    }

    private func updatePolling() {
        let shouldPoll = isPlaying && subscriptionEnded && nowPlayingURL != nil
        guard shouldPoll, let url = nowPlayingURL else {
            pollTask?.cancel()
            pollTask = nil
            return
        }
        guard pollTask == nil else { return }

        let fetcher = self.fetcher
        let sleep = self.sleep
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                if let document = try? await fetcher.document(at: url), !Task.isCancelled {
                    self?.apply(document)
                }
                do {
                    try await sleep(Self.pollInterval)
                } catch {
                    return
                }
            }
        }
    }

    private func apply(_ document: NowPlayingDocument) {
        // The in-stream parser that supplies stream album and cover is not part of this flight yet, so the JSON document is the only source.
        metadata = NowPlayingMetadata.merge(document, streamAlbum: nil, streamCover: nil)
    }
}
