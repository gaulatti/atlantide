import Foundation
import Testing
@testable import AtlantideResilience

private let nowPlayingDocumentURL = URL(string: "https://media.invalid/now-playing.json")!
private let nowPlayingEventsURL = URL(string: "https://media.invalid/now-playing/events")!
private let albumDocumentJSON = #"{"album":"Album D","cover":"https://media.invalid/d.jpg"}"#

private actor FakeNowPlayingTransport: NowPlayingTransport {
    private(set) var eventURLs: [URL] = []
    private(set) var documentURLs: [URL] = []
    private var documentBody: Data
    private let eventFailure: (any Error)?
    private var streams: [AsyncThrowingStream<UInt8, any Error>.Continuation] = []

    init(documentBody: String = albumDocumentJSON, eventFailure: (any Error)? = nil) {
        self.documentBody = Data(documentBody.utf8)
        self.eventFailure = eventFailure
    }

    func eventBytes(from url: URL) async throws -> AsyncThrowingStream<UInt8, any Error> {
        eventURLs.append(url)
        if let eventFailure {
            throw eventFailure
        }
        let (stream, continuation) = AsyncThrowingStream.makeStream(of: UInt8.self, throwing: (any Error).self)
        streams.append(continuation)
        return stream
    }

    func document(from url: URL) async throws -> Data {
        documentURLs.append(url)
        return documentBody
    }

    func send(_ text: String) {
        guard let continuation = streams.last else { return }
        for byte in text.utf8 {
            continuation.yield(byte)
        }
    }
}

private actor SleepRecorder {
    private(set) var durations: [Duration] = []

    func record(_ duration: Duration) {
        durations.append(duration)
    }
}

@MainActor
private func waitUntil(_ condition: () async -> Bool) async {
    for _ in 0..<2000 {
        if await condition() { return }
        await Task.yield()
    }
}

@MainActor
private func settle() async {
    for _ in 0..<50 {
        await Task.yield()
    }
}

@Suite struct NowPlayingControllerTests {
    @Test @MainActor func selectStartsTheSubscriptionAtTheEventsURL() async {
        let transport = FakeNowPlayingTransport()
        let controller = NowPlayingController(transport: transport, sleep: { _ in })

        controller.select(nowPlayingURL: nowPlayingDocumentURL)
        await waitUntil { await transport.eventURLs.count == 1 }

        #expect(await transport.eventURLs == [nowPlayingEventsURL])
        #expect(await transport.documentURLs.isEmpty)
    }

    @Test @MainActor func nilURLMakesNoRequest() async {
        let transport = FakeNowPlayingTransport()
        let controller = NowPlayingController(transport: transport, sleep: { _ in })

        controller.select(nowPlayingURL: nil)
        controller.setPlaying(true)
        await settle()

        #expect(await transport.eventURLs.isEmpty)
        #expect(await transport.documentURLs.isEmpty)
        #expect(controller.snapshot == nil)
    }

    @Test @MainActor func blankLineDispatchesTheDocumentAndTheDocumentWinsForAlbumAndCover() async {
        let transport = FakeNowPlayingTransport()
        let controller = NowPlayingController(transport: transport, sleep: { _ in })
        controller.select(nowPlayingURL: nowPlayingDocumentURL)
        await waitUntil { await transport.eventURLs.count == 1 }

        await transport.send(
            "event: now-playing\ndata: {\"album\":\"Album E\",\"cover\":\"https://media.invalid/e.jpg\"}\n\n"
        )
        await waitUntil { controller.snapshot != nil }

        #expect(controller.snapshot?.album == "Album E")
        #expect(controller.snapshot?.cover == "https://media.invalid/e.jpg")
        #expect(await transport.documentURLs.isEmpty)
    }

    @Test @MainActor func stoppedTearsTheSubscriptionDown() async {
        let transport = FakeNowPlayingTransport()
        let controller = NowPlayingController(transport: transport, sleep: { _ in })
        controller.select(nowPlayingURL: nowPlayingDocumentURL)
        await waitUntil { await transport.eventURLs.count == 1 }
        await transport.send("event: now-playing\ndata: {\"album\":\"Before\"}\n\n")
        await waitUntil { controller.snapshot != nil }

        controller.stop()
        await transport.send("event: now-playing\ndata: {\"album\":\"After\"}\n\n")
        await settle()

        #expect(controller.snapshot == nil)
    }

    @Test @MainActor func healthySubscriptionDoesNotPoll() async {
        let transport = FakeNowPlayingTransport()
        let sleeps = SleepRecorder()
        let controller = NowPlayingController(transport: transport, sleep: { await sleeps.record($0) })
        controller.select(nowPlayingURL: nowPlayingDocumentURL)
        await waitUntil { await transport.eventURLs.count == 1 }

        controller.setPlaying(true)
        await settle()

        #expect(await transport.documentURLs.isEmpty)
        #expect(await sleeps.durations.isEmpty)
    }

    @Test @MainActor func fallbackPollRunsOnlyWhilePlayingEvery10Seconds() async {
        let transport = FakeNowPlayingTransport(eventFailure: URLError(.cannotConnectToHost))
        let sleeps = SleepRecorder()
        let controller = NowPlayingController(transport: transport, sleep: { await sleeps.record($0) })

        controller.select(nowPlayingURL: nowPlayingDocumentURL)
        controller.setPlaying(false)
        await waitUntil { await transport.eventURLs.count == 1 }
        await settle()
        #expect(await transport.documentURLs.isEmpty)

        controller.setPlaying(true)
        await waitUntil { await transport.documentURLs.count >= 2 }

        #expect(await transport.documentURLs.allSatisfy { $0 == nowPlayingDocumentURL })
        #expect(controller.snapshot?.album == "Album D")
        #expect(controller.snapshot?.cover == "https://media.invalid/d.jpg")
        let recorded = await sleeps.durations
        #expect(!recorded.isEmpty)
        #expect(recorded.allSatisfy { $0 == .seconds(10) })

        controller.setPlaying(false)
        await settle()
        let settled = await transport.documentURLs.count
        await settle()
        #expect(await transport.documentURLs.count == settled)
    }

    @Test @MainActor func stopCancelsTheFallbackPoll() async {
        let transport = FakeNowPlayingTransport(eventFailure: URLError(.cannotConnectToHost))
        let controller = NowPlayingController(transport: transport, sleep: { _ in })
        controller.select(nowPlayingURL: nowPlayingDocumentURL)
        controller.setPlaying(true)
        await waitUntil { await transport.documentURLs.count >= 1 }

        controller.stop()
        await settle()
        let settled = await transport.documentURLs.count
        controller.setPlaying(true)
        await settle()

        #expect(await transport.documentURLs.count == settled)
        #expect(controller.snapshot == nil)
    }
}
