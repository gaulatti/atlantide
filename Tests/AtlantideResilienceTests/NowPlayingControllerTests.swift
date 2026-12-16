import Foundation
import Testing
@testable import AtlantideResilience

private let documentPayload = #"{"version":1,"station":{"name":"Palazzo"},"kind":"song","title":"Night Drive","album":"Doc Album","coverUrl":"https://img.example/doc.jpg"}"#

private let nowPlayingURL = URL(string: "https://mattone.example/now-playing.json")!
private let eventsURL = URL(string: "https://mattone.example/now-playing/events")!
private let documentMetadata = NowPlayingMetadata(album: "Doc Album", coverUrl: "https://img.example/doc.jpg")

private actor ControllerTransport: NowPlayingByteTransport {
    enum Behavior: Sendable {
        /// Yields the event, then keeps the connection open until cancelled.
        case open(String)
        /// Yields the event, then ends the connection.
        case finish(String)
        case failure
    }

    private let behavior: Behavior
    private(set) var requests: [URLRequest] = []

    init(behavior: Behavior) {
        self.behavior = behavior
    }

    func bytes(for request: URLRequest) async throws -> AsyncThrowingStream<UInt8, Error> {
        requests.append(request)
        switch behavior {
        case .failure:
            throw URLError(.cannotConnectToHost)
        case let .open(text):
            let data = Array(text.utf8)
            return AsyncThrowingStream { continuation in
                for byte in data {
                    continuation.yield(byte)
                }
            }
        case let .finish(text):
            let data = Array(text.utf8)
            return AsyncThrowingStream { continuation in
                for byte in data {
                    continuation.yield(byte)
                }
                continuation.finish()
            }
        }
    }
}

private actor ScriptedFetcher {
    private(set) var fetchedURLs: [URL] = []
    private let document: NowPlayingDocument?

    init(document: NowPlayingDocument?) {
        self.document = document
    }

    func fetch(_ url: URL) async throws -> NowPlayingDocument {
        fetchedURLs.append(url)
        guard let document else { throw URLError(.timedOut) }
        return document
    }
}

/// Mocked clock: records each requested interval and yields instead of waiting.
private actor PollClock {
    private(set) var requested: [Duration] = []

    func sleep(_ duration: Duration) async throws {
        requested.append(duration)
        await Task.yield()
        try Task.checkCancellation()
    }
}

/// Mocked clock that parks every sleep until the test opens it; no real time passes.
private actor SleepGate {
    private(set) var parked = 0
    private var continuations: [CheckedContinuation<Void, Never>] = []

    func sleep(_ duration: Duration) async throws {
        parked += 1
        await withCheckedContinuation { continuations.append($0) }
        try Task.checkCancellation()
    }

    func open() {
        for continuation in continuations {
            continuation.resume()
        }
        continuations.removeAll()
    }
}

@MainActor
private final class MetadataSink {
    private(set) var values: [NowPlayingMetadata] = []

    func record(_ metadata: NowPlayingMetadata) {
        values.append(metadata)
    }
}

private func decodedDocument() throws -> NowPlayingDocument {
    try JSONDecoder().decode(NowPlayingDocument.self, from: Data(documentPayload.utf8))
}

private func sseEvent(_ payload: String) -> String {
    "event: now-playing\ndata: \(payload)\n\n"
}

@MainActor
private func waitUntil(_ condition: () async -> Bool) async {
    for _ in 0..<5000 {
        if await condition() { return }
        await Task.yield()
    }
}

@MainActor
private func settle() async {
    for _ in 0..<200 {
        await Task.yield()
    }
}

@Test @MainActor func nilNowPlayingUrlMakesNoRequestAtAll() async throws {
    let transport = ControllerTransport(behavior: .open(sseEvent(documentPayload)))
    let fetcher = ScriptedFetcher(document: try decodedDocument())
    let clock = PollClock()
    let sink = MetadataSink()
    let controller = NowPlayingController(
        nowPlayingURL: nil,
        eventStream: NowPlayingEventStream(transport: transport),
        fetchDocument: { try await fetcher.fetch($0) },
        sleep: { try await clock.sleep($0) },
        onMetadata: { sink.record($0) }
    )

    controller.start()
    controller.playbackChanged(isPlaying: true)
    await settle()

    #expect(await transport.requests.isEmpty)
    #expect(await fetcher.fetchedURLs.isEmpty)
    #expect(await clock.requested.isEmpty)
    #expect(sink.values.isEmpty)
    controller.stop()
}

@Test @MainActor func subscriptionDocumentIsPublishedWithDocumentAlbumAndCover() async throws {
    let transport = ControllerTransport(behavior: .finish(sseEvent(documentPayload)))
    let fetcher = ScriptedFetcher(document: nil)
    let clock = PollClock()
    let sink = MetadataSink()
    let controller = NowPlayingController(
        nowPlayingURL: nowPlayingURL,
        eventStream: NowPlayingEventStream(transport: transport),
        fetchDocument: { try await fetcher.fetch($0) },
        sleep: { try await clock.sleep($0) },
        onMetadata: { sink.record($0) }
    )

    controller.start()
    await waitUntil { sink.values.count == 1 }

    #expect(sink.values == [documentMetadata])
    let requests = await transport.requests
    #expect(requests.count == 1)
    #expect(requests[0].url == eventsURL)
    controller.stop()
}

@Test @MainActor func liveSubscriptionDoesNotPollWhilePlaying() async throws {
    let transport = ControllerTransport(behavior: .open(sseEvent(documentPayload)))
    let fetcher = ScriptedFetcher(document: try decodedDocument())
    let clock = PollClock()
    let sink = MetadataSink()
    let controller = NowPlayingController(
        nowPlayingURL: nowPlayingURL,
        eventStream: NowPlayingEventStream(transport: transport),
        fetchDocument: { try await fetcher.fetch($0) },
        sleep: { try await clock.sleep($0) },
        onMetadata: { sink.record($0) }
    )

    controller.start()
    controller.playbackChanged(isPlaying: true)
    await waitUntil { sink.values.count == 1 }
    await settle()

    #expect(sink.values == [documentMetadata])
    #expect(await fetcher.fetchedURLs.isEmpty)
    #expect(await clock.requested.isEmpty)
    controller.stop()
}

@Test @MainActor func failedSubscriptionDoesNotPollWhileNotPlaying() async throws {
    let transport = ControllerTransport(behavior: .failure)
    let fetcher = ScriptedFetcher(document: try decodedDocument())
    let clock = PollClock()
    let sink = MetadataSink()
    let controller = NowPlayingController(
        nowPlayingURL: nowPlayingURL,
        eventStream: NowPlayingEventStream(transport: transport),
        fetchDocument: { try await fetcher.fetch($0) },
        sleep: { try await clock.sleep($0) },
        onMetadata: { sink.record($0) }
    )

    controller.start()
    await settle()

    #expect(await transport.requests.count == 1)
    #expect(await fetcher.fetchedURLs.isEmpty)
    #expect(await clock.requested.isEmpty)
    #expect(sink.values.isEmpty)
    controller.stop()
}

@Test @MainActor func failedSubscriptionPollsEvery10SecondsWhilePlaying() async throws {
    #expect(NowPlayingController.pollInterval == .seconds(10))
    let transport = ControllerTransport(behavior: .failure)
    let fetcher = ScriptedFetcher(document: try decodedDocument())
    let clock = PollClock()
    let sink = MetadataSink()
    let controller = NowPlayingController(
        nowPlayingURL: nowPlayingURL,
        eventStream: NowPlayingEventStream(transport: transport),
        fetchDocument: { try await fetcher.fetch($0) },
        sleep: { try await clock.sleep($0) },
        onMetadata: { sink.record($0) }
    )

    controller.start()
    controller.playbackChanged(isPlaying: true)
    await waitUntil { sink.values.count >= 3 }
    controller.stop()

    #expect(sink.values.allSatisfy { $0 == documentMetadata })
    #expect(await fetcher.fetchedURLs.allSatisfy { $0 == nowPlayingURL })
    let requested = await clock.requested
    #expect(requested.count >= 2)
    #expect(requested.allSatisfy { $0 == .seconds(10) })
}

@Test @MainActor func stoppingPlaybackHaltsPolling() async throws {
    let transport = ControllerTransport(behavior: .failure)
    let fetcher = ScriptedFetcher(document: try decodedDocument())
    let clock = PollClock()
    let sink = MetadataSink()
    let controller = NowPlayingController(
        nowPlayingURL: nowPlayingURL,
        eventStream: NowPlayingEventStream(transport: transport),
        fetchDocument: { try await fetcher.fetch($0) },
        sleep: { try await clock.sleep($0) },
        onMetadata: { sink.record($0) }
    )

    controller.start()
    controller.playbackChanged(isPlaying: true)
    await waitUntil { await fetcher.fetchedURLs.count >= 1 }
    controller.playbackChanged(isPlaying: false)
    await settle()
    let fetchesAfterPause = await fetcher.fetchedURLs.count
    await settle()

    #expect(await fetcher.fetchedURLs.count == fetchesAfterPause)
    controller.stop()
}

@Test @MainActor func pollSleepDoesNotKeepADroppedControllerAlive() async throws {
    let transport = ControllerTransport(behavior: .failure)
    let fetcher = ScriptedFetcher(document: try decodedDocument())
    let gate = SleepGate()
    let sink = MetadataSink()
    weak var released: NowPlayingController?
    do {
        let controller = NowPlayingController(
            nowPlayingURL: nowPlayingURL,
            eventStream: NowPlayingEventStream(transport: transport),
            fetchDocument: { try await fetcher.fetch($0) },
            sleep: { try await gate.sleep($0) },
            onMetadata: { sink.record($0) }
        )
        released = controller
        controller.start()
        controller.playbackChanged(isPlaying: true)
        await waitUntil { await gate.parked == 1 }
    }

    // The poll is parked in its 10 s sleep; it must not be what keeps the controller alive.
    #expect(released == nil)
    await gate.open()
    await settle()

    // The next turn sees the controller gone and ends without another fetch or sleep.
    #expect(await fetcher.fetchedURLs.count == 1)
    #expect(await gate.parked == 1)
    #expect(sink.values == [documentMetadata])
}

@Test @MainActor func stopCancelsPollingAndNothingIsPublishedAfterwards() async throws {
    let transport = ControllerTransport(behavior: .failure)
    let fetcher = ScriptedFetcher(document: try decodedDocument())
    let clock = PollClock()
    let sink = MetadataSink()
    let controller = NowPlayingController(
        nowPlayingURL: nowPlayingURL,
        eventStream: NowPlayingEventStream(transport: transport),
        fetchDocument: { try await fetcher.fetch($0) },
        sleep: { try await clock.sleep($0) },
        onMetadata: { sink.record($0) }
    )

    controller.start()
    controller.playbackChanged(isPlaying: true)
    await waitUntil { await fetcher.fetchedURLs.count >= 1 }
    controller.stop()
    await settle()
    let fetchesAtStop = await fetcher.fetchedURLs.count
    let publishedAtStop = sink.values.count

    controller.playbackChanged(isPlaying: true)
    controller.start()
    await settle()

    #expect(await fetcher.fetchedURLs.count == fetchesAtStop)
    #expect(sink.values.count == publishedAtStop)
}
