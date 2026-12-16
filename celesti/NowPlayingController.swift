import Foundation
import OSLog

private let nowPlayingLog = Logger(subsystem: "com.gaulatti.celesti", category: "NowPlaying")

/// Owns the now-playing subscription and the JSON poll fallback for the selected channel.
///
/// The subscription runs from `start(nowPlayingURL:)` until `stop()`. The poll runs only when
/// the subscription has ended or failed and playback is playing, and it is torn down on stop.
@MainActor
final class NowPlayingController {
    typealias Sleep = @Sendable (Duration) async throws -> Void

    static let pollInterval: Duration = .seconds(10)

    private let transport: any NowPlayingEventTransport
    private let documentClient: any ChannelLibraryHTTPClient
    private let sleep: Sleep
    private let onUpdate: @MainActor (NowPlayingAlbumCover) -> Void

    private var nowPlayingURL: URL?
    private var subscriptionTask: Task<Void, Never>?
    private var subscriptionFailed = false
    private var isPlaying = false
    private var pollTask: Task<Void, Never>?
    private var pollGeneration = 0

    init(
        transport: any NowPlayingEventTransport = URLSessionNowPlayingEventTransport(),
        documentClient: any ChannelLibraryHTTPClient = URLSessionChannelLibraryHTTPClient(),
        sleep: @escaping Sleep = { duration in try await Task.sleep(for: duration) },
        onUpdate: @escaping @MainActor (NowPlayingAlbumCover) -> Void
    ) {
        self.transport = transport
        self.documentClient = documentClient
        self.sleep = sleep
        self.onUpdate = onUpdate
    }

    /// Replaces any previous subscription. A nil URL only tears the previous one down and makes no request.
    func start(nowPlayingURL: URL?) {
        stop()
        guard let nowPlayingURL else { return }
        self.nowPlayingURL = nowPlayingURL
        let eventsURL = NowPlayingDocument.eventsURL(forNowPlayingURL: nowPlayingURL)
        subscriptionTask = Task { await self.runSubscription(eventsURL: eventsURL) }
    }

    func playbackChanged(isPlaying: Bool) {
        self.isPlaying = isPlaying
        updatePolling()
    }

    /// Tears everything down when the live channel group is left, whichever route cleared it.
    /// Returns true when it did, so the caller can drop the album and cover it is showing.
    func channelGroupChanged(hadGroup: Bool, hasGroup: Bool) -> Bool {
        guard hadGroup, !hasGroup else { return false }
        stop()
        return true
    }

    func stop() {
        subscriptionTask?.cancel()
        subscriptionTask = nil
        cancelPolling()
        nowPlayingURL = nil
        subscriptionFailed = false
        isPlaying = false
    }

    private func runSubscription(eventsURL: URL) async {
        var request = URLRequest(url: eventsURL)
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        do {
            let bytes = try await transport.events(for: request)
            var splitter = NowPlayingEventSplitter()
            for try await byte in bytes {
                guard !Task.isCancelled else { return }
                if let payload = splitter.append(byte) {
                    deliverEvent(payload)
                }
            }
        } catch {
            nowPlayingLog.error("Now-playing subscription failed")
        }
        guard !Task.isCancelled else { return }
        nowPlayingLog.log("Now-playing subscription ended; polling while playing")
        subscriptionFailed = true
        updatePolling()
    }

    private func deliverEvent(_ payload: String) {
        do {
            let document = try JSONDecoder().decode(NowPlayingDocument.self, from: Data(payload.utf8))
            publish(document)
        } catch {
            nowPlayingLog.error("Dropped a now-playing event that did not decode")
        }
    }

    private func publish(_ document: NowPlayingDocument) {
        // JSON wins for album and cover; no stream-supplied values exist yet, so the stream side is nil.
        onUpdate(NowPlayingMerge.albumAndCover(document: document, streamAlbum: nil, streamCover: nil))
    }

    private func updatePolling() {
        guard subscriptionFailed, isPlaying, let nowPlayingURL else {
            cancelPolling()
            return
        }
        guard pollTask == nil else { return }
        pollGeneration += 1
        let generation = pollGeneration
        pollTask = Task { await self.runPolling(url: nowPlayingURL, generation: generation) }
    }

    private func cancelPolling() {
        pollTask?.cancel()
        pollTask = nil
        pollGeneration += 1
    }

    private func runPolling(url: URL, generation: Int) async {
        while !Task.isCancelled && isPlaying {
            await fetchDocument(url: url)
            guard !Task.isCancelled && isPlaying else { break }
            do {
                try await sleep(Self.pollInterval)
            } catch {
                break
            }
        }
        if pollGeneration == generation {
            pollTask = nil
        }
    }

    private func fetchDocument(url: URL) async {
        do {
            let (data, response) = try await documentClient.data(for: URLRequest(url: url))
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                throw URLError(.badServerResponse)
            }
            let document = try JSONDecoder().decode(NowPlayingDocument.self, from: data)
            guard isPlaying, !Task.isCancelled else { return }
            publish(document)
        } catch {
            nowPlayingLog.error("Now-playing poll failed")
        }
    }
}
