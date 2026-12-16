import Foundation
import Testing
@testable import AtlantideResilience

@MainActor
@Test func nilNowPlayingURLMakesNoRequestsEvenWhenPlaying() async throws {
    let transport = ScriptedNowPlayingTransport(sessions: [])
    let fetcher = ScriptedNowPlayingFetcher(documents: [])
    let clock = PollClock()
    let controller = makeController(transport: transport, fetcher: fetcher, clock: clock)

    controller.select(nowPlayingURL: nil)
    controller.playbackChanged(to: .playing)
    await settle()

    #expect(await transport.requestedURLs.isEmpty)
    #expect(await fetcher.requestedURLs.isEmpty)
    #expect(await clock.requestedDurations.isEmpty)
    #expect(controller.metadata == nil)
}

@MainActor
@Test func subscriptionUsesTheEventsURLDerivedFromTheNowPlayingBase() async throws {
    let transport = ScriptedNowPlayingTransport(sessions: [.success(finishedStream())])
    let controller = makeController(transport: transport)

    controller.select(nowPlayingURL: nowPlayingJSON)
    await waitUntil { await transport.requestedURLs.count == 1 }

    #expect(await transport.requestedURLs == [URL(string: "https://device.example/now-playing/events")!])
}

@MainActor
@Test func subscribedDocumentUpdatesMetadata() async throws {
    let (stream, continuation) = AsyncThrowingStream.makeStream(of: UInt8.self, throwing: (any Error).self)
    let transport = ScriptedNowPlayingTransport(sessions: [.success(stream)])
    let controller = makeController(transport: transport)

    controller.select(nowPlayingURL: nowPlayingJSON)
    await waitUntil { await transport.requestedURLs.count == 1 }
    for byte in Array("event: now-playing\ndata: {\"album\":\"Blue Hour\",\"cover\":\"https://covers.example/a.jpg\"}\n\n".utf8) {
        continuation.yield(byte)
    }
    await waitUntil { controller.metadata != nil }

    #expect(controller.metadata?.album == "Blue Hour")
    #expect(controller.metadata?.cover == URL(string: "https://covers.example/a.jpg"))
    continuation.finish()
}

@MainActor
@Test func pollRunsOnlyAfterSubscriptionFailsAndOnlyWhilePlaying() async throws {
    let transport = ScriptedNowPlayingTransport(sessions: [.failure(URLError(.cannotConnectToHost))])
    let fetcher = ScriptedNowPlayingFetcher(documents: [
        NowPlayingDocument(album: "Poll 1", cover: nil),
        NowPlayingDocument(album: "Poll 2", cover: nil),
    ])
    let clock = PollClock()
    let controller = makeController(transport: transport, fetcher: fetcher, clock: clock)

    controller.select(nowPlayingURL: nowPlayingJSON)
    await waitUntil { await transport.requestedURLs.count == 1 }
    await settle()
    #expect(await fetcher.requestedURLs.isEmpty)

    controller.playbackChanged(to: .playing)
    await waitUntil {
        let fetches = await fetcher.requestedURLs.count
        let sleeps = await clock.requestedDurations.count
        return fetches == 1 && sleeps == 1
    }
    #expect(await clock.requestedDurations == [.seconds(10)])
    #expect(controller.metadata?.album == "Poll 1")

    clock.tick()
    await waitUntil { await fetcher.requestedURLs.count == 2 }
    #expect(controller.metadata?.album == "Poll 2")
    #expect(await fetcher.requestedURLs == [
        URL(string: "https://device.example/now-playing.json")!,
        URL(string: "https://device.example/now-playing.json")!,
    ])

    controller.playbackChanged(to: .paused)
    clock.tick()
    await settle()
    #expect(await fetcher.requestedURLs.count == 2)
}

@MainActor
@Test func pollDoesNotStartWhileTheSubscriptionIsStillOpen() async throws {
    let (stream, continuation) = AsyncThrowingStream.makeStream(of: UInt8.self, throwing: (any Error).self)
    let transport = ScriptedNowPlayingTransport(sessions: [.success(stream)])
    let fetcher = ScriptedNowPlayingFetcher(documents: [NowPlayingDocument(album: "Polled", cover: nil)])
    let clock = PollClock()
    let controller = makeController(transport: transport, fetcher: fetcher, clock: clock)

    controller.select(nowPlayingURL: nowPlayingJSON)
    await waitUntil { await transport.requestedURLs.count == 1 }
    controller.playbackChanged(to: .playing)
    await settle()
    #expect(await fetcher.requestedURLs.isEmpty)
    #expect(await clock.requestedDurations.isEmpty)

    continuation.finish()
    await waitUntil { await fetcher.requestedURLs.count == 1 }
    #expect(controller.metadata?.album == "Polled")
}

@MainActor
@Test func stopCancelsSubscriptionAndPollAndDoesNotRestart() async throws {
    let transport = ScriptedNowPlayingTransport(sessions: [.failure(URLError(.cannotConnectToHost))])
    let fetcher = ScriptedNowPlayingFetcher(documents: [NowPlayingDocument(album: "Before stop", cover: nil)])
    let clock = PollClock()
    let controller = makeController(transport: transport, fetcher: fetcher, clock: clock)

    controller.select(nowPlayingURL: nowPlayingJSON)
    await waitUntil { await transport.requestedURLs.count == 1 }
    controller.playbackChanged(to: .playing)
    await waitUntil { await fetcher.requestedURLs.count == 1 }

    controller.stop()
    clock.tick()
    controller.playbackChanged(to: .playing)
    await settle()

    #expect(await fetcher.requestedURLs.count == 1)
    #expect(await transport.requestedURLs.count == 1)
    #expect(controller.metadata == nil)
}

@MainActor
@Test func stoppedPlaybackTearsDownWithoutRestartingOnNextPlaying() async throws {
    let transport = ScriptedNowPlayingTransport(sessions: [.failure(URLError(.cannotConnectToHost))])
    let fetcher = ScriptedNowPlayingFetcher(documents: [NowPlayingDocument(album: "Polled", cover: nil)])
    let clock = PollClock()
    let controller = makeController(transport: transport, fetcher: fetcher, clock: clock)

    controller.select(nowPlayingURL: nowPlayingJSON)
    await waitUntil { await transport.requestedURLs.count == 1 }
    controller.playbackChanged(to: .playing)
    await waitUntil { await fetcher.requestedURLs.count == 1 }

    controller.playbackChanged(to: .stopped)
    controller.playbackChanged(to: .playing)
    clock.tick()
    await settle()

    #expect(await transport.requestedURLs.count == 1)
    #expect(await fetcher.requestedURLs.count == 1)
    #expect(controller.metadata == nil)
}

// MARK: - Helpers

private let nowPlayingJSON = URL(string: "https://device.example/now-playing.json")!

@MainActor
private func makeController(
    transport: ScriptedNowPlayingTransport? = nil,
    fetcher: ScriptedNowPlayingFetcher? = nil,
    clock: PollClock? = nil
) -> NowPlayingController {
    let clock = clock ?? PollClock()
    return NowPlayingController(
        transport: transport ?? ScriptedNowPlayingTransport(sessions: []),
        fetcher: fetcher ?? ScriptedNowPlayingFetcher(documents: []),
        sleep: { duration in try await clock.sleep(duration) }
    )
}

private func finishedStream() -> AsyncThrowingStream<UInt8, any Error> {
    AsyncThrowingStream { $0.finish() }
}

@MainActor
private func settle() async {
    for _ in 0..<200 {
        await Task.yield()
    }
}

@MainActor
private func waitUntil(_ condition: () async -> Bool) async {
    for _ in 0..<2000 {
        if await condition() { return }
        await Task.yield()
    }
}

/// Hands out scripted subscription sessions in order; fails once they run out.
actor ScriptedNowPlayingTransport: NowPlayingEventTransport {
    private(set) var requestedURLs: [URL] = []
    private var sessions: [Result<AsyncThrowingStream<UInt8, any Error>, any Error>]

    init(sessions: [Result<AsyncThrowingStream<UInt8, any Error>, any Error>]) {
        self.sessions = sessions
    }

    func bytes(for url: URL) async throws -> AsyncThrowingStream<UInt8, any Error> {
        requestedURLs.append(url)
        guard !sessions.isEmpty else { throw URLError(.cannotConnectToHost) }
        return try sessions.removeFirst().get()
    }
}

/// Returns scripted documents in order, then repeats the last one; fails when none are scripted.
actor ScriptedNowPlayingFetcher: NowPlayingDocumentFetching {
    private(set) var requestedURLs: [URL] = []
    private var documents: [NowPlayingDocument]

    init(documents: [NowPlayingDocument]) {
        self.documents = documents
    }

    func document(at url: URL) async throws -> NowPlayingDocument {
        requestedURLs.append(url)
        guard let first = documents.first else { throw URLError(.badServerResponse) }
        if documents.count > 1 {
            documents.removeFirst()
        }
        return first
    }
}

/// A test-driven poll clock: each `sleep` records its duration and waits for a `tick`.
/// Cancelling the sleeping task ends the wait with `CancellationError`.
actor PollClock {
    private(set) var requestedDurations: [Duration] = []
    private let ticks: AsyncStream<Void>
    private let tickContinuation: AsyncStream<Void>.Continuation

    init() {
        let (ticks, continuation) = AsyncStream.makeStream(of: Void.self)
        self.ticks = ticks
        self.tickContinuation = continuation
    }

    nonisolated func tick() {
        tickContinuation.yield(())
    }

    func sleep(_ duration: Duration) async throws {
        requestedDurations.append(duration)
        var iterator = ticks.makeAsyncIterator()
        guard await iterator.next() != nil else { throw CancellationError() }
    }
}
