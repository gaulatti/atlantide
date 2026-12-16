import Foundation
import OSLog

private let nowPlayingLog = Logger(subsystem: "com.gaulatti.celesti", category: "NowPlaying")

protocol NowPlayingTransport: Sendable {
    /// Opens `<base>/now-playing/events` and yields the raw response bytes.
    func eventBytes(from url: URL) async throws -> AsyncThrowingStream<UInt8, any Error>
    /// Fetches the now-playing JSON document.
    func document(from url: URL) async throws -> Data
}

struct URLSessionNowPlayingTransport: NowPlayingTransport {
    let session: URLSession

    init(session: URLSession = .shared) {
        self.session = session
    }

    func eventBytes(from url: URL) async throws -> AsyncThrowingStream<UInt8, any Error> {
        var request = URLRequest(url: url)
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        request.cachePolicy = .reloadIgnoringLocalCacheData
        let (bytes, response) = try await session.bytes(for: request)
        try Self.requireSuccess(response)
        return AsyncThrowingStream { continuation in
            let pump = Task {
                do {
                    for try await byte in bytes {
                        continuation.yield(byte)
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in pump.cancel() }
        }
    }

    func document(from url: URL) async throws -> Data {
        var request = URLRequest(url: url)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        let (data, response) = try await session.data(for: request)
        try Self.requireSuccess(response)
        return data
    }

    private static func requireSuccess(_ response: URLResponse) throws {
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw URLError(.badServerResponse)
        }
    }
}

/// Owns the now-playing subscription and the fallback poll for the selected channel.
/// The subscription runs while a channel with `nowPlayingUrl` is selected. The poll runs only
/// after the subscription has failed or ended, and only while playback is playing.
@MainActor
final class NowPlayingController {
    typealias Sleep = @Sendable (Duration) async throws -> Void

    static let pollInterval: Duration = .seconds(10)

    /// Called with the merged snapshot whenever it changes, and with nil when the controller tears down.
    var onChange: ((NowPlayingSnapshot?) -> Void)?

    private let transport: any NowPlayingTransport
    private let sleep: Sleep

    private(set) var snapshot: NowPlayingSnapshot?
    private var documentURL: URL?
    private var isPlaying = false
    private var fallbackActive = false
    private var generation = 0
    private var subscription: Task<Void, Never>?
    private var poll: Task<Void, Never>?

    init(
        transport: any NowPlayingTransport = URLSessionNowPlayingTransport(),
        sleep: @escaping Sleep = { try await Task.sleep(for: $0) }
    ) {
        self.transport = transport
        self.sleep = sleep
    }

    /// Starts the subscription for a new now-playing URL. A nil URL, or a URL already in use, is a no-op or a teardown.
    func select(nowPlayingURL: URL?) {
        if nowPlayingURL == documentURL { return }
        tearDown()
        guard let nowPlayingURL, let eventsURL = NowPlayingEndpoints.eventsURL(documentURL: nowPlayingURL) else {
            return
        }
        documentURL = nowPlayingURL
        startSubscription(eventsURL: eventsURL, generation: generation)
    }

    /// Records the playback state. The fallback poll runs only while this is true.
    func setPlaying(_ playing: Bool) {
        isPlaying = playing
        if playing {
            startPollIfNeeded()
        } else {
            poll?.cancel()
            poll = nil
        }
    }

    /// Tears down the subscription and the poll.
    func stop() {
        tearDown()
    }

    private func tearDown() {
        generation += 1
        subscription?.cancel()
        subscription = nil
        poll?.cancel()
        poll = nil
        documentURL = nil
        isPlaying = false
        fallbackActive = false
        publish(nil)
    }

    private func startSubscription(eventsURL: URL, generation gen: Int) {
        subscription = Task { [transport] in
            do {
                let bytes = try await transport.eventBytes(from: eventsURL)
                var parser = ServerSentEventParser()
                for try await byte in bytes {
                    for event in parser.append(byte) where event.name == NowPlayingEndpoints.eventName {
                        guard gen == self.generation else { return }
                        guard let document = try? NowPlayingDocument.decode(Data(event.data.utf8)) else {
                            nowPlayingLog.error("Ignoring a now-playing event that is not a v1 document")
                            continue
                        }
                        self.apply(document, generation: gen)
                    }
                }
            } catch {
                nowPlayingLog.error("Now-playing subscription failed; falling back to polling")
            }
            guard !Task.isCancelled, gen == self.generation else { return }
            self.enterFallback(generation: gen)
        }
    }

    private func enterFallback(generation gen: Int) {
        guard gen == generation else { return }
        fallbackActive = true
        startPollIfNeeded()
    }

    private func startPollIfNeeded() {
        guard fallbackActive, isPlaying, poll == nil, let documentURL else { return }
        let gen = generation
        poll = Task {
            while !Task.isCancelled {
                await self.fetchDocument(url: documentURL, generation: gen)
                do {
                    try await self.sleep(Self.pollInterval)
                } catch {
                    return
                }
            }
        }
    }

    private func fetchDocument(url: URL, generation gen: Int) async {
        do {
            let data = try await transport.document(from: url)
            guard gen == generation else { return }
            apply(try NowPlayingDocument.decode(data), generation: gen)
        } catch {
            nowPlayingLog.error("Now-playing poll failed")
        }
    }

    private func apply(_ document: NowPlayingDocument, generation gen: Int) {
        guard gen == generation else { return }
        publish(NowPlayingMerge.merge(stream: nil, document: document))
    }

    private func publish(_ next: NowPlayingSnapshot?) {
        guard next != snapshot else { return }
        snapshot = next
        onChange?(next)
    }
}
