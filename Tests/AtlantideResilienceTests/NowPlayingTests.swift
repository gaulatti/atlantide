import Foundation
import Testing
@testable import AtlantideResilience

private let songJSON = #"{"version":1,"station":{"name":"Palazzo"},"kind":"song","title":"Io domani","artist":"Marcella Bella","album":"Le mie più belle canzoni","coverUrl":"https://palazzo.test/cover.jpg","startedAt":"2026-12-15T21:04:05Z","durationSeconds":214.3,"playbackId":"song-playback-42"}"#
private let documentURL = URL(string: "https://palazzo.test/now-playing.json")!
private let eventsURL = URL(string: "https://palazzo.test/now-playing/events")!

private func sseEvent(_ json: String) -> [String] {
    ["event: now-playing", "data: \(json)", ""]
}

private enum TransportFailure: Error {
    case refused
    case dropped
}

private actor FakeNowPlayingTransport: NowPlayingTransport {
    enum Ending: Sendable {
        case open
        case finish
        case fail
    }

    private let eventLines: [String]
    private let ending: Ending
    private let connectFails: Bool
    private let documentBody: Data?
    private(set) var eventRequests: [URL] = []
    private(set) var documentRequests: [URL] = []

    init(eventLines: [String] = [], ending: Ending = .open, connectFails: Bool = false, documentBody: Data? = nil) {
        self.eventLines = eventLines
        self.ending = ending
        self.connectFails = connectFails
        self.documentBody = documentBody
    }

    func events(at url: URL) async throws -> AsyncThrowingStream<String, Error> {
        eventRequests.append(url)
        if connectFails { throw TransportFailure.refused }
        let lines = eventLines
        let ending = ending
        return AsyncThrowingStream { continuation in
            for line in lines {
                continuation.yield(line)
            }
            switch ending {
            case .open: break
            case .finish: continuation.finish()
            case .fail: continuation.finish(throwing: TransportFailure.dropped)
            }
        }
    }

    func document(at url: URL) async throws -> Data {
        documentRequests.append(url)
        guard let documentBody else { throw TransportFailure.dropped }
        return documentBody
    }
}

private actor SleepRecorder {
    private(set) var durations: [Duration] = []

    func pause(_ duration: Duration) async throws {
        durations.append(duration)
        try await Task.sleep(for: .milliseconds(1))
    }
}

@MainActor
private final class DocumentCollector {
    var documents: [NowPlayingDocument] = []
}

@MainActor
private func waitUntil(_ condition: () async -> Bool) async {
    for _ in 0..<5000 {
        if await condition() { return }
        try? await Task.sleep(for: .milliseconds(1))
    }
    Issue.record("condition was not reached in time")
}

// MARK: - Document schema

@Test func documentDecodesTheV1SchemaAndIgnoresUnknownFields() throws {
    let document = try NowPlayingDocument.decode(Data(songJSON.utf8))

    #expect(document == NowPlayingDocument(
        kind: "song",
        title: "Io domani",
        artist: "Marcella Bella",
        album: "Le mie più belle canzoni",
        coverURL: URL(string: "https://palazzo.test/cover.jpg"),
        playbackID: "song-playback-42"
    ))
}

@Test func documentNullsAndWrongTypesReadAsAbsentFields() throws {
    let json = #"{"version":1,"kind":null,"title":null,"artist":12,"album":"Live","coverUrl":false,"playbackId":"p"}"#

    let document = try NowPlayingDocument.decode(Data(json.utf8))

    #expect(document.kind == nil)
    #expect(document.title == nil)
    #expect(document.artist == nil)
    #expect(document.album == "Live")
    #expect(document.coverURL == nil)
    #expect(document.playbackID == "p")
}

@Test func documentRefusesOtherVersionsAndAMissingVersion() {
    #expect(throws: DecodingError.self) {
        try NowPlayingDocument.decode(Data(#"{"version":2,"kind":"song"}"#.utf8))
    }
    #expect(throws: DecodingError.self) {
        try NowPlayingDocument.decode(Data(#"{"kind":"song"}"#.utf8))
    }
}

@Test func documentCoverMustBeAnHTTPURL() throws {
    let json = #"{"version":1,"coverUrl":"ftp://palazzo.test/cover.jpg"}"#

    let document = try NowPlayingDocument.decode(Data(json.utf8))

    #expect(document.coverURL == nil)
}

// MARK: - Channel link

@Test func channelNowPlayingUrlDecodesLeniently() throws {
    let json = """
    [
      {"id":"a","tvgName":"A","streamUrl":"https://s.test/a","medium":"television","nowPlayingUrl":"https://palazzo.test/now-playing.json"},
      {"id":"b","tvgName":"B","streamUrl":"https://s.test/b","medium":"radio","nowPlayingUrl":null},
      {"id":"c","tvgName":"C","streamUrl":"https://s.test/c","medium":"automatic"},
      {"id":"d","tvgName":"D","streamUrl":"https://s.test/d","medium":"automatic","nowPlayingUrl":7},
      {"id":"e","tvgName":"E","streamUrl":"https://s.test/e","medium":"automatic","nowPlayingUrl":"ftp://palazzo.test/x.json"}
    ]
    """

    let channels = try JSONDecoder().decode([CelestiChannel].self, from: Data(json.utf8))

    #expect(channels.map(\.id) == ["a", "b", "c", "d", "e"])
    #expect(channels.map(\.nowPlayingURL) == [documentURL, nil, nil, nil, nil])
}

// MARK: - Server-Sent Events

@Test func eventParserDeliversOnlyCompletedNowPlayingEvents() {
    var parser = NowPlayingEventParser()
    let lines = [
        ": keep-alive",
        "",
        "event: now-playing",
        "data: \(songJSON)",
        "",
        "event: other",
        "data: {}",
        "",
        "event: now-playing",
        "data: {broken",
        "",
        "id: 7",
        "retry: 1000",
        "stray",
        "data: \(songJSON)",
        "",
    ]
    var outputs: [Result<NowPlayingDocument, Error>] = []
    for line in lines {
        if let output = parser.consume(line) {
            outputs.append(output)
        }
    }

    #expect(outputs.count == 2)
    #expect((try? outputs[0].get())?.title == "Io domani")
    switch outputs[1] {
    case .success:
        Issue.record("a malformed now-playing event decoded")
    case .failure:
        break
    }
}

@Test func eventParserJoinsMultilineDataWithNewlines() throws {
    var parser = NowPlayingEventParser()
    let lines = ["event: now-playing", #"data: {"version":1,"#, #"data: "kind":"idle"}"#, ""]
    var output: Result<NowPlayingDocument, Error>?
    for line in lines {
        if let result = parser.consume(line) {
            output = result
        }
    }

    let document = try #require(output).get()
    #expect(document.kind == "idle")
}

// MARK: - Merge

@Test func documentWinsForCoverAndAlbumAndTheStreamKeepsTheRest() throws {
    let stream = NowPlayingDetails(
        title: "Io domani",
        artist: "Marcella Bella",
        album: "Stream album",
        coverURL: URL(string: "https://stream.test/c.jpg"),
        playbackID: "stream-id"
    )
    let document = try NowPlayingDocument.decode(Data(songJSON.utf8))

    let merged = NowPlayingMerge.merge(stream: stream, document: document)

    #expect(merged == NowPlayingDetails(
        title: "Io domani",
        artist: "Marcella Bella",
        album: "Le mie più belle canzoni",
        coverURL: URL(string: "https://palazzo.test/cover.jpg"),
        playbackID: "stream-id"
    ))
}

@Test func nullDocumentFieldsLeaveTheStreamCoverAndAlbum() throws {
    let stream = NowPlayingDetails(
        title: nil,
        artist: nil,
        album: "Stream album",
        coverURL: URL(string: "https://stream.test/c.jpg"),
        playbackID: nil
    )
    let document = try NowPlayingDocument.decode(Data(#"{"version":1,"album":null,"coverUrl":null}"#.utf8))

    let merged = NowPlayingMerge.merge(stream: stream, document: document)

    #expect(merged.album == "Stream album")
    #expect(merged.coverURL == URL(string: "https://stream.test/c.jpg"))
}

@Test func missingStreamFieldsFallBackToTheDocument() throws {
    let document = try NowPlayingDocument.decode(Data(songJSON.utf8))

    let merged = NowPlayingMerge.merge(stream: .empty, document: document)

    #expect(merged == NowPlayingDetails(
        title: "Io domani",
        artist: "Marcella Bella",
        album: "Le mie più belle canzoni",
        coverURL: URL(string: "https://palazzo.test/cover.jpg"),
        playbackID: "song-playback-42"
    ))
}

@Test func missingDocumentFieldsLeaveTheStreamTitleArtistAndPlaybackID() throws {
    let stream = NowPlayingDetails(
        title: "Stream title",
        artist: "Stream artist",
        album: nil,
        coverURL: nil,
        playbackID: "stream-id"
    )
    let document = try NowPlayingDocument.decode(Data(#"{"version":1,"title":null,"artist":null,"playbackId":null}"#.utf8))

    let merged = NowPlayingMerge.merge(stream: stream, document: document)

    #expect(merged == stream)
}

// MARK: - Session

@Test @MainActor func sessionDeliversStreamedDocumentsAndDoesNotPoll() async {
    let transport = FakeNowPlayingTransport(eventLines: sseEvent(songJSON), ending: .open, documentBody: Data(songJSON.utf8))
    let recorder = SleepRecorder()
    let collector = DocumentCollector()
    let session = NowPlayingDocumentSession(
        documentURL: documentURL,
        transport: transport,
        pollInterval: .seconds(10),
        pause: { try await recorder.pause($0) }
    ) { collector.documents.append($0) }

    session.start()
    await waitUntil { collector.documents.count == 1 }
    session.stop()

    #expect(collector.documents.first?.title == "Io domani")
    #expect(await transport.eventRequests == [eventsURL])
    #expect(await transport.documentRequests.isEmpty)
    #expect(await recorder.durations.isEmpty)
}

@Test @MainActor func failedStreamFallsBackToPollingEveryTenSecondsWhilePlaying() async {
    let transport = FakeNowPlayingTransport(ending: .fail, documentBody: Data(songJSON.utf8))
    let recorder = SleepRecorder()
    let collector = DocumentCollector()
    let session = NowPlayingDocumentSession(
        documentURL: documentURL,
        transport: transport,
        pollInterval: .seconds(10),
        pause: { try await recorder.pause($0) }
    ) { collector.documents.append($0) }

    session.setPlaying(true)
    session.start()
    await waitUntil { collector.documents.count >= 2 }
    session.stop()

    #expect(await transport.documentRequests.first == documentURL)
    let durations = await recorder.durations
    #expect(!durations.isEmpty)
    #expect(durations.allSatisfy { $0 == .seconds(10) })
}

@Test @MainActor func endedStreamAlsoFallsBackToPolling() async {
    let transport = FakeNowPlayingTransport(eventLines: [], ending: .finish, documentBody: Data(songJSON.utf8))
    let recorder = SleepRecorder()
    let collector = DocumentCollector()
    let session = NowPlayingDocumentSession(
        documentURL: documentURL,
        transport: transport,
        pollInterval: .seconds(10),
        pause: { try await recorder.pause($0) }
    ) { collector.documents.append($0) }

    session.setPlaying(true)
    session.start()
    await waitUntil { collector.documents.count >= 1 }
    session.stop()

    #expect(await transport.documentRequests.contains(documentURL))
}

@Test @MainActor func pollingWaitsUntilThePlaybackIsPlaying() async {
    let transport = FakeNowPlayingTransport(connectFails: true, documentBody: Data(songJSON.utf8))
    let recorder = SleepRecorder()
    let collector = DocumentCollector()
    let session = NowPlayingDocumentSession(
        documentURL: documentURL,
        transport: transport,
        pollInterval: .seconds(10),
        pause: { try await recorder.pause($0) }
    ) { collector.documents.append($0) }

    session.start()
    await waitUntil { await recorder.durations.count >= 2 }
    #expect(await transport.documentRequests.isEmpty)

    session.setPlaying(true)
    await waitUntil { await transport.documentRequests.count >= 1 }
    session.stop()

    #expect(collector.documents.count >= 1)
}

@Test @MainActor func rejectedPollsDeliverNothingAndKeepPolling() async {
    let transport = FakeNowPlayingTransport(connectFails: true, documentBody: nil)
    let recorder = SleepRecorder()
    let collector = DocumentCollector()
    let session = NowPlayingDocumentSession(
        documentURL: documentURL,
        transport: transport,
        pollInterval: .seconds(10),
        pause: { try await recorder.pause($0) }
    ) { collector.documents.append($0) }

    session.setPlaying(true)
    session.start()
    await waitUntil { await transport.documentRequests.count >= 2 }
    session.stop()

    #expect(collector.documents.isEmpty)
}

@Test @MainActor func stopCancelsPollingAndNoRequestFollows() async {
    let transport = FakeNowPlayingTransport(connectFails: true, documentBody: Data(songJSON.utf8))
    let recorder = SleepRecorder()
    let collector = DocumentCollector()
    let session = NowPlayingDocumentSession(
        documentURL: documentURL,
        transport: transport,
        pollInterval: .seconds(10),
        pause: { try await recorder.pause($0) }
    ) { collector.documents.append($0) }

    session.setPlaying(true)
    session.start()
    await waitUntil { await transport.documentRequests.count >= 2 }
    session.stop()
    let settled = await transport.documentRequests.count
    for _ in 0..<50 {
        await Task.yield()
    }
    try? await Task.sleep(for: .milliseconds(20))

    #expect(await transport.documentRequests.count == settled)
}

// MARK: - Controller

@Test @MainActor func channelWithoutNowPlayingUrlMakesNoRequests() async {
    let transport = FakeNowPlayingTransport(eventLines: sseEvent(songJSON), ending: .open, documentBody: Data(songJSON.utf8))
    let controller = NowPlayingController(transport: transport)

    controller.select(channelID: "a", nowPlayingURL: nil)
    controller.setPlaying(true)
    for _ in 0..<20 {
        await Task.yield()
    }

    #expect(await transport.eventRequests.isEmpty)
    #expect(await transport.documentRequests.isEmpty)
    #expect(controller.details == nil)
}

@Test @MainActor func channelWithNowPlayingUrlPublishesTheDocumentAndClearsOnStop() async {
    let transport = FakeNowPlayingTransport(eventLines: sseEvent(songJSON), ending: .open)
    let controller = NowPlayingController(transport: transport)

    controller.select(channelID: "a", nowPlayingURL: documentURL)
    await waitUntil { controller.details != nil }

    #expect(controller.details == NowPlayingDetails(
        title: "Io domani",
        artist: "Marcella Bella",
        album: "Le mie più belle canzoni",
        coverURL: URL(string: "https://palazzo.test/cover.jpg"),
        playbackID: "song-playback-42"
    ))
    controller.stop()
    #expect(controller.details == nil)
}

@Test @MainActor func reselectingTheSameChannelKeepsItsSubscription() async {
    let transport = FakeNowPlayingTransport(ending: .open)
    let controller = NowPlayingController(transport: transport)

    controller.select(channelID: "a", nowPlayingURL: documentURL)
    await waitUntil { await transport.eventRequests.count == 1 }
    controller.select(channelID: "a", nowPlayingURL: documentURL)
    for _ in 0..<20 {
        await Task.yield()
    }

    #expect(await transport.eventRequests.count == 1)
    controller.stop()
}

@Test @MainActor func switchingChannelsReplacesTheSubscription() async {
    let transport = FakeNowPlayingTransport(ending: .open)
    let controller = NowPlayingController(transport: transport)
    let otherURL = URL(string: "https://other.test/now-playing.json")!

    controller.select(channelID: "a", nowPlayingURL: documentURL)
    await waitUntil { await transport.eventRequests.count == 1 }
    controller.select(channelID: "b", nowPlayingURL: otherURL)
    await waitUntil { await transport.eventRequests.count == 2 }

    #expect(await transport.eventRequests == [
        eventsURL,
        URL(string: "https://other.test/now-playing/events")!,
    ])
    controller.stop()
}

@Test @MainActor func defaultControllerPollsThroughTheRealClockWhenTheStreamFails() async {
    let transport = FakeNowPlayingTransport(ending: .fail, documentBody: Data(songJSON.utf8))
    let controller = NowPlayingController(transport: transport, pollInterval: .milliseconds(1))

    controller.select(channelID: "a", nowPlayingURL: documentURL)
    controller.setPlaying(true)
    await waitUntil { controller.details != nil }
    controller.stop()

    #expect(await transport.documentRequests.first == documentURL)
}

@Test @MainActor func controllerBuildsItsDefaultTransport() {
    let controller = NowPlayingController()

    #expect(controller.details == nil)
}

@Test @MainActor func sessionLogsAMalformedEventAndKeepsListening() async {
    let transport = FakeNowPlayingTransport(eventLines: ["event: now-playing", "data: {broken", ""] + sseEvent(songJSON), ending: .open)
    let collector = DocumentCollector()
    let session = NowPlayingDocumentSession(
        documentURL: documentURL,
        transport: transport,
        pollInterval: .seconds(10),
        pause: { _ in }
    ) { collector.documents.append($0) }

    session.start()
    await waitUntil { collector.documents.count == 1 }
    session.stop()

    #expect(collector.documents.first?.title == "Io domani")
}

// MARK: - URLSession transport (network stubbed at URLProtocol)

private final class NowPlayingStubProtocol: URLProtocol {
    nonisolated(unsafe) static var responses: [String: (status: Int, body: String)] = [:]

    override class func canInit(with request: URLRequest) -> Bool {
        true
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        guard let url = request.url else { return }
        let reply = NowPlayingStubProtocol.responses[url.path] ?? (status: 404, body: "")
        let response = HTTPURLResponse(url: url, statusCode: reply.status, httpVersion: "HTTP/1.1", headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(reply.body.utf8))
        if reply.body == "drop" {
            client?.urlProtocol(self, didFailWithError: URLError(.networkConnectionLost))
            return
        }
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

/// A line sequence that is deliberately not Sendable (a class without a Sendable conformance).
private final class NonSendableLines: AsyncSequence {
    typealias Element = String

    struct AsyncIterator: AsyncIteratorProtocol {
        var remaining: [String]

        mutating func next() async throws -> String? {
            remaining.isEmpty ? nil : remaining.removeFirst()
        }
    }

    private let lines: [String]

    init(_ lines: [String]) {
        self.lines = lines
    }

    func makeAsyncIterator() -> AsyncIterator {
        AsyncIterator(remaining: lines)
    }
}

private func stubbedTransport(_ responses: [String: (status: Int, body: String)]) -> URLSessionNowPlayingTransport {
    NowPlayingStubProtocol.responses = responses
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [NowPlayingStubProtocol.self]
    return URLSessionNowPlayingTransport(session: URLSession(configuration: configuration))
}

@Suite(.serialized)
struct NowPlayingTransportTests {
    @Test func eventsReadTheServerSentLinesOfASuccessfulStream() async throws {
        let transport = stubbedTransport(["/now-playing/events": (status: 200, body: "event: now-playing\ndata: \(songJSON)\n\n")])
        let stream = try await transport.events(at: eventsURL)

        var lines: [String] = []
        for try await line in stream {
            lines.append(line)
        }

        #expect(lines.first == "event: now-playing")
        #expect(lines.contains("data: \(songJSON)"))
    }

    @Test func eventsEndWithTheErrorWhenTheConnectionDropsMidStream() async throws {
        let transport = stubbedTransport(["/now-playing/events": (status: 200, body: "drop")])

        // Platforms differ on whether the drop surfaces while opening the
        // stream or while reading it; either way it must end with the error.
        await #expect(throws: URLError.self) {
            let stream = try await transport.events(at: eventsURL)
            for try await _ in stream {}
        }
    }

    // Regression (CI run 49760150407): the drop above can surface while opening the stream, which left the
    // relay's mid-stream failure path unmeasured. A line sequence that fails after one line pins it on every platform.
    @Test func relayForwardsTheLinesThenEndsWithTheirError() async {
        let failing = AsyncThrowingStream<String, Error> { continuation in
            continuation.yield("event: now-playing")
            continuation.finish(throwing: URLError(.networkConnectionLost))
        }
        let relayed = URLSessionNowPlayingTransport.relay(failing)

        var lines: [String] = []
        var failure: Error?
        do {
            for try await line in relayed {
                lines.append(line)
            }
        } catch {
            failure = error
        }

        #expect(lines == ["event: now-playing"])
        #expect((failure as? URLError)?.code == .networkConnectionLost)
    }

    @Test func relayEndsWithoutErrorWhenTheLinesEnd() async throws {
        let finished = AsyncThrowingStream<String, Error> { continuation in
            continuation.yield("data: {}")
            continuation.finish()
        }

        var lines: [String] = []
        for try await line in URLSessionNowPlayingTransport.relay(finished) {
            lines.append(line)
        }

        #expect(lines == ["data: {}"])
    }

    // Regression (open notice "Swift compile risk in the SSE pump", CI run 49765212989 never compiled the unit
    // target): the relay must accept a line sequence that is not Sendable, as `URLSession.AsyncBytes.lines` may be,
    // under the package's Swift 6 language mode.
    @Test func relayAcceptsANonSendableLineSequence() async throws {
        var lines: [String] = []
        for try await line in URLSessionNowPlayingTransport.relay(NonSendableLines(["event: now-playing", ""])) {
            lines.append(line)
        }

        #expect(lines == ["event: now-playing", ""])
    }

    @Test func eventsRefuseAFailedResponse() async {
        let transport = stubbedTransport(["/now-playing/events": (status: 503, body: "")])

        await #expect(throws: URLError.self) {
            try await transport.events(at: eventsURL)
        }
    }

    @Test func documentReturnsTheBodyOfASuccessfulPoll() async throws {
        let transport = stubbedTransport(["/now-playing.json": (status: 200, body: songJSON)])

        let data = try await transport.document(at: documentURL)

        #expect(data == Data(songJSON.utf8))
    }

    @Test func documentRefusesAFailedPoll() async {
        let transport = stubbedTransport(["/now-playing.json": (status: 500, body: "")])

        await #expect(throws: URLError.self) {
            try await transport.document(at: documentURL)
        }
    }
}

@Test @MainActor func playbackStatesDrivePollingAndStoppedEndsTheSubscription() async {
    let transport = FakeNowPlayingTransport(connectFails: true, documentBody: Data(songJSON.utf8))
    let controller = NowPlayingController(transport: transport, pollInterval: .milliseconds(1))

    controller.select(channelID: "a", nowPlayingURL: documentURL)
    controller.playbackChanged(.starting)
    controller.playbackChanged(.playing)
    await waitUntil { controller.details != nil }
    controller.playbackChanged(.stopped)

    #expect(controller.details == nil)
}
