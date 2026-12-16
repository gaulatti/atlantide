import Foundation
import OSLog

private let nowPlayingLog = Logger(subsystem: "com.gaulatti.celesti", category: "NowPlaying")

/// Owns the now-playing subscription for one channel. Falls back to polling the JSON
/// every 10 s, only while playing and only while the event subscription is not live.
@MainActor
final class NowPlayingController {
    static let pollInterval: Duration = .seconds(10)

    typealias FetchDocument = @Sendable (URL) async throws -> NowPlayingDocument
    typealias Sleep = @Sendable (Duration) async throws -> Void

    private let nowPlayingURL: URL?
    private let eventStream: NowPlayingEventStream
    private let fetchDocument: FetchDocument
    private let sleep: Sleep
    private let onMetadata: (NowPlayingMetadata) -> Void

    private enum SubscriptionState {
        case idle
        case connecting
        case live
        case ended
    }

    private var subscriptionTask: Task<Void, Never>?
    private var pollTask: Task<Void, Never>?
    private var subscriptionState: SubscriptionState = .idle
    private var isPlaying = false
    private var isStopped = false

    init(
        nowPlayingURL: URL?,
        eventStream: NowPlayingEventStream = NowPlayingEventStream(),
        fetchDocument: @escaping FetchDocument,
        sleep: @escaping Sleep,
        onMetadata: @escaping (NowPlayingMetadata) -> Void
    ) {
        self.nowPlayingURL = nowPlayingURL
        self.eventStream = eventStream
        self.fetchDocument = fetchDocument
        self.sleep = sleep
        self.onMetadata = onMetadata
    }

    /// Starts the event subscription. A nil nowPlayingUrl makes no request at all.
    func start() {
        guard let nowPlayingURL, subscriptionTask == nil, !isStopped else { return }
        let eventsURL = NowPlayingDocument.eventsURL(base: NowPlayingDocument.base(for: nowPlayingURL))
        subscriptionState = .connecting
        subscriptionTask = Task { [weak self] in
            await self?.runSubscription(eventsURL: eventsURL)
        }
    }

    /// Polls only while playing. Stopping playback halts polling but keeps the subscription.
    func playbackChanged(isPlaying: Bool) {
        self.isPlaying = isPlaying
        reconcilePoll()
    }

    /// Cancels the subscription and any poll. The controller does not restart afterwards.
    func stop() {
        isStopped = true
        subscriptionTask?.cancel()
        subscriptionTask = nil
        pollTask?.cancel()
        pollTask = nil
    }

    private func runSubscription(eventsURL: URL) async {
        do {
            let documents = try await eventStream.documents(eventsURL: eventsURL)
            subscriptionState = .live
            reconcilePoll()
            for try await document in documents {
                publish(document)
            }
        } catch {
            nowPlayingLog.error("Now-playing events failed: \(error.localizedDescription, privacy: .public)")
        }
        subscriptionState = .ended
        reconcilePoll()
    }

    /// Polls only after the subscription has failed or ended, and only while playing.
    /// A subscription that is still connecting or live never triggers a poll.
    private func reconcilePoll() {
        guard !isStopped, isPlaying, subscriptionState == .ended, let nowPlayingURL else {
            pollTask?.cancel()
            pollTask = nil
            return
        }
        guard pollTask == nil else { return }
        let fetch = fetchDocument
        let pause = sleep
        let interval = Self.pollInterval
        // The controller is held only between a fetch and its publish, never across the sleep,
        // so a dropped controller ends the poll on its next turn. A cancelled sleep ends the loop.
        pollTask = Task { [weak self] in
            repeat {
                guard let self else { return }
                if let document = try? await fetch(nowPlayingURL) {
                    self.publish(document)
                }
            } while (try? await pause(interval)) != nil
        }
    }

    private func publish(_ document: NowPlayingDocument) {
        guard !isStopped else { return }
        onMetadata(NowPlayingDocument.merge(document: document, streamAlbum: nil, streamCover: nil))
    }
}
