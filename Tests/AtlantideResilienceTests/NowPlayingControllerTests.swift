import Foundation
import Testing
@testable import AtlantideResilience

private let nowPlayingURL = URL(string: "https://media.invalid/palazzo/now-playing.json")!
private let eventsURL = URL(string: "https://media.invalid/palazzo/now-playing/events")!

private actor ScriptedEventTransport: NowPlayingEventTransport {
    enum Outcome: Sendable {
        /// The bytes arrive and then the stream ends.
        case finished([UInt8])
        /// The bytes arrive and the stream stays open.
        case open([UInt8])
        case failure
    }

    private var outcomes: [Outcome]
    private(set) var requests: [URLRequest] = []

    init(_ outcomes: [Outcome]) {
        self.outcomes = outcomes
    }

    func events(for request: URLRequest) async throws -> AsyncThrowingStream<UInt8, Error> {
        requests.append(request)
        switch outcomes.removeFirst() {
        case let .finished(bytes):
            return AsyncThrowingStream { continuation in
                bytes.forEach { continuation.yield($0) }
                continuation.finish()
            }
        case let .open(bytes):
            return AsyncThrowingStream { continuation in
                bytes.forEach { continuation.yield($0) }
            }
        case .failure:
            throw URLError(.cannotConnectToHost)
        }
    }
}

private actor ScriptedDocumentClient: ChannelLibraryHTTPClient {
    private var bodies: [String]
    private let status: Int
    private(set) var requests: [URLRequest] = []

    init(bodies: [String], status: Int = 200) {
        self.bodies = bodies
        self.status = status
    }

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        requests.append(request)
        guard !bodies.isEmpty else { throw URLError(.resourceUnavailable) }
        let body = bodies.removeFirst()
        return (
            Data(body.utf8),
            HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
        )
    }
}

/// Records every requested sleep and ends the poll loop by throwing once `limit` sleeps have been requested.
private actor RecordingSleep {
    private(set) var durations: [Duration] = []
    private let limit: Int

    init(limit: Int) {
        self.limit = limit
    }

    func sleep(_ duration: Duration) async throws {
        durations.append(duration)
        if durations.count >= limit {
            throw CancellationError()
        }
    }
}

private func sseBytes(_ text: String) -> [UInt8] {
    Array(text.utf8)
}

/// Lets queued main-actor work run, bounded so a failing expectation cannot hang the test.
@MainActor
private func settle(until condition: () async -> Bool) async {
    for _ in 0..<2_000 {
        if await condition() { return }
        await Task.yield()
    }
}

@MainActor
private final class UpdateRecorder {
    private(set) var updates: [NowPlayingAlbumCover] = []

    func record(_ update: NowPlayingAlbumCover) {
        updates.append(update)
    }
}

@Test @MainActor func subscriptionDeliversTheDocumentAlbumAndCoverFromTheEventsEndpoint() async {
    let transport = ScriptedEventTransport([
        .finished(sseBytes("event: now-playing\ndata: {\"album\":\"Live\",\"cover\":\"https://media.invalid/c.jpg\"}\n\n")),
    ])
    let documents = ScriptedDocumentClient(bodies: [])
    let updates = UpdateRecorder()
    let controller = NowPlayingController(
        transport: transport,
        documentClient: documents,
        sleep: { _ in throw CancellationError() },
        onUpdate: { updates.record($0) }
    )

    controller.start(nowPlayingURL: nowPlayingURL)
    await settle { updates.updates.count == 1 }

    #expect(updates.updates == [NowPlayingAlbumCover(album: "Live", cover: "https://media.invalid/c.jpg")])
    let requests = await transport.requests
    #expect(requests.map(\.url) == [eventsURL])
    #expect(requests.first?.value(forHTTPHeaderField: "Accept") == "text/event-stream")
    #expect(await documents.requests.isEmpty)
}

@Test @MainActor func aNilNowPlayingURLMakesNoRequestEvenWhilePlaying() async {
    let transport = ScriptedEventTransport([])
    let documents = ScriptedDocumentClient(bodies: [])
    let sleep = RecordingSleep(limit: 1)
    let controller = NowPlayingController(
        transport: transport,
        documentClient: documents,
        sleep: { try await sleep.sleep($0) },
        onUpdate: { _ in }
    )

    controller.start(nowPlayingURL: nil)
    controller.playbackChanged(isPlaying: true)
    await Task.yield()
    await Task.yield()

    #expect(await transport.requests.isEmpty)
    #expect(await documents.requests.isEmpty)
    #expect(await sleep.durations.isEmpty)
}

@Test @MainActor func aLiveSubscriptionDoesNotPollEvenWhilePlaying() async {
    let transport = ScriptedEventTransport([
        .open(sseBytes("event: now-playing\ndata: {\"album\":\"Open\"}\n\n")),
    ])
    let documents = ScriptedDocumentClient(bodies: ["{\"album\":\"Polled\"}"])
    let sleep = RecordingSleep(limit: 1)
    let updates = UpdateRecorder()
    let controller = NowPlayingController(
        transport: transport,
        documentClient: documents,
        sleep: { try await sleep.sleep($0) },
        onUpdate: { updates.record($0) }
    )

    controller.start(nowPlayingURL: nowPlayingURL)
    await settle { updates.updates.count == 1 }
    controller.playbackChanged(isPlaying: true)
    for _ in 0..<50 { await Task.yield() }

    #expect(updates.updates == [NowPlayingAlbumCover(album: "Open", cover: nil)])
    #expect(await documents.requests.isEmpty)
    #expect(await sleep.durations.isEmpty)
    controller.stop()
}

@Test @MainActor func failedSubscriptionPollsTheNowPlayingJSONEvery10SecondsOnlyWhilePlaying() async {
    let transport = ScriptedEventTransport([.failure])
    let documents = ScriptedDocumentClient(bodies: ["{\"album\":\"Polled\",\"cover\":\"https://media.invalid/p.jpg\"}"])
    let sleep = RecordingSleep(limit: 1)
    let updates = UpdateRecorder()
    let controller = NowPlayingController(
        transport: transport,
        documentClient: documents,
        sleep: { try await sleep.sleep($0) },
        onUpdate: { updates.record($0) }
    )

    controller.start(nowPlayingURL: nowPlayingURL)
    await settle { await transport.requests.count == 1 }
    for _ in 0..<50 { await Task.yield() }
    #expect(await documents.requests.isEmpty)

    controller.playbackChanged(isPlaying: true)
    await settle { updates.updates.count == 1 }

    #expect(updates.updates == [NowPlayingAlbumCover(album: "Polled", cover: "https://media.invalid/p.jpg")])
    #expect(await documents.requests.map(\.url) == [nowPlayingURL])
    #expect(await sleep.durations == [.seconds(10)])
}

@Test @MainActor func pollingStopsWhenPlaybackStops() async {
    let transport = ScriptedEventTransport([.failure])
    let documents = ScriptedDocumentClient(bodies: Array(repeating: "{\"album\":\"Loop\"}", count: 50))
    let sleep = RecordingSleep(limit: 1_000)
    let updates = UpdateRecorder()
    let controller = NowPlayingController(
        transport: transport,
        documentClient: documents,
        sleep: { try await sleep.sleep($0) },
        onUpdate: { updates.record($0) }
    )

    controller.start(nowPlayingURL: nowPlayingURL)
    controller.playbackChanged(isPlaying: true)
    await settle { await sleep.durations.count >= 1 }
    controller.playbackChanged(isPlaying: false)
    let requestsAtPause = await documents.requests.count
    for _ in 0..<50 { await Task.yield() }

    #expect(await documents.requests.count == requestsAtPause)
    #expect(await sleep.durations.count <= requestsAtPause)
    controller.stop()
}

@Test @MainActor func stopTearsDownTheSubscriptionAndThePollSoNothingIsRequestedAfterwards() async {
    let transport = ScriptedEventTransport([.failure, .failure])
    let documents = ScriptedDocumentClient(bodies: Array(repeating: "{\"album\":\"Late\"}", count: 50))
    let sleep = RecordingSleep(limit: 1_000)
    let controller = NowPlayingController(
        transport: transport,
        documentClient: documents,
        sleep: { try await sleep.sleep($0) },
        onUpdate: { _ in }
    )

    controller.start(nowPlayingURL: nowPlayingURL)
    controller.playbackChanged(isPlaying: true)
    await settle { await sleep.durations.count >= 1 }
    controller.stop()
    controller.playbackChanged(isPlaying: true)
    for _ in 0..<50 { await Task.yield() }
    let requestsAfterStop = await documents.requests.count
    let sleepsAfterStop = await sleep.durations.count
    for _ in 0..<50 { await Task.yield() }

    #expect(await transport.requests.count == 1)
    #expect(await documents.requests.count == requestsAfterStop)
    #expect(await sleep.durations.count == sleepsAfterStop)
}

@Test @MainActor func aDocumentThatDoesNotDecodeIsDroppedWithoutPublishing() async {
    let transport = ScriptedEventTransport([
        .finished(sseBytes("event: now-playing\ndata: not json\n\n")),
    ])
    let updates = UpdateRecorder()
    let controller = NowPlayingController(
        transport: transport,
        documentClient: ScriptedDocumentClient(bodies: []),
        sleep: { _ in throw CancellationError() },
        onUpdate: { updates.record($0) }
    )

    controller.start(nowPlayingURL: nowPlayingURL)
    await settle { await transport.requests.count == 1 }
    for _ in 0..<50 { await Task.yield() }

    #expect(updates.updates.isEmpty)
    controller.stop()
}

@Test @MainActor func leavingTheChannelGroupStopsTheFallbackPollWhilePlaybackWasStillPlaying() async {
    let transport = ScriptedEventTransport([.failure])
    let documents = ScriptedDocumentClient(bodies: Array(repeating: "{\"album\":\"Old\"}", count: 50))
    let sleep = RecordingSleep(limit: 1_000)
    let controller = NowPlayingController(
        transport: transport,
        documentClient: documents,
        sleep: { try await sleep.sleep($0) },
        onUpdate: { _ in }
    )

    controller.start(nowPlayingURL: nowPlayingURL)
    controller.playbackChanged(isPlaying: true)
    await settle { await sleep.durations.count >= 1 }
    #expect(controller.channelGroupChanged(hadGroup: true, hasGroup: false))
    for _ in 0..<50 { await Task.yield() }
    let requestsAfterLeaving = await documents.requests.count
    let sleepsAfterLeaving = await sleep.durations.count
    for _ in 0..<50 { await Task.yield() }

    #expect(await documents.requests.count == requestsAfterLeaving)
    #expect(await sleep.durations.count == sleepsAfterLeaving)
}

@Test @MainActor func onlyLeavingTheChannelGroupClosesTheLiveSubscription() async {
    let (stream, continuation) = AsyncThrowingStream<UInt8, Error>.makeStream()
    let (terminations, terminated) = AsyncStream<Void>.makeStream()
    continuation.onTermination = { _ in terminated.yield() }
    let transport = SingleStreamTransport(stream: stream)
    let updates = UpdateRecorder()
    let controller = NowPlayingController(
        transport: transport,
        documentClient: ScriptedDocumentClient(bodies: []),
        sleep: { _ in throw CancellationError() },
        onUpdate: { updates.record($0) }
    )
    let event = sseBytes("event: now-playing\ndata: {\"album\":\"Open\"}\n\n")

    controller.start(nowPlayingURL: nowPlayingURL)
    #expect(!controller.channelGroupChanged(hadGroup: false, hasGroup: true))
    #expect(!controller.channelGroupChanged(hadGroup: true, hasGroup: true))
    #expect(!controller.channelGroupChanged(hadGroup: false, hasGroup: false))
    event.forEach { continuation.yield($0) }
    await settle { updates.updates.count == 1 }
    #expect(updates.updates.count == 1)

    #expect(controller.channelGroupChanged(hadGroup: true, hasGroup: false))
    var iterator = terminations.makeAsyncIterator()
    await iterator.next()
    event.forEach { continuation.yield($0) }
    for _ in 0..<50 { await Task.yield() }

    #expect(updates.updates.count == 1)
}

@Test @MainActor func aPollAnsweredWithANonSuccessStatusPublishesNothing() async {
    let documents = ScriptedDocumentClient(bodies: ["{\"album\":\"Error page\"}"], status: 503)
    let sleep = RecordingSleep(limit: 1)
    let updates = UpdateRecorder()
    let controller = NowPlayingController(
        transport: ScriptedEventTransport([.failure]),
        documentClient: documents,
        sleep: { try await sleep.sleep($0) },
        onUpdate: { updates.record($0) }
    )

    controller.start(nowPlayingURL: nowPlayingURL)
    controller.playbackChanged(isPlaying: true)
    await settle { await sleep.durations.count == 1 }

    #expect(await documents.requests.count == 1)
    #expect(updates.updates.isEmpty)
    controller.stop()
}

/// The default sleep is cancelled by `stop()` straight away, so no time is waited.
@Test @MainActor func stopCancelsThePollWhileItWaitsOnTheDefaultSleep() async {
    let documents = ScriptedDocumentClient(bodies: ["{}", "{}"])
    let updates = UpdateRecorder()
    let controller = NowPlayingController(
        transport: ScriptedEventTransport([.failure]),
        documentClient: documents,
        onUpdate: { updates.record($0) }
    )

    controller.start(nowPlayingURL: nowPlayingURL)
    controller.playbackChanged(isPlaying: true)
    await settle { updates.updates.count == 1 }
    for _ in 0..<50 { await Task.yield() }
    controller.stop()
    for _ in 0..<50 { await Task.yield() }

    #expect(await documents.requests.count == 1)
}

private struct SingleStreamTransport: NowPlayingEventTransport {
    let stream: AsyncThrowingStream<UInt8, Error>

    func events(for request: URLRequest) async throws -> AsyncThrowingStream<UInt8, Error> {
        stream
    }
}
