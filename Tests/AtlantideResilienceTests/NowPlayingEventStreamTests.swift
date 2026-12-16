import Foundation
import Testing
@testable import AtlantideResilience

private func splitterPayloads(_ text: String) -> [String] {
    var splitter = NowPlayingSSESplitter()
    var payloads: [String] = []
    for byte in text.utf8 {
        if let payload = splitter.consume(byte) {
            payloads.append(payload)
        }
    }
    return payloads
}

private func documentJSON(title: String) -> String {
    #"{"version":1,"station":{"name":"Palazzo"},"kind":"song","title":"\#(title)"}"#
}

@Test func blankLineDispatchesTheNowPlayingEvent() {
    let payloads = splitterPayloads("event: now-playing\ndata: {\"version\":1}\n\n")

    #expect(payloads == [#"{"version":1}"#])
}

@Test func blankLinesSurviveTheSplitSoConsecutiveEventsStayApart() {
    let payloads = splitterPayloads(
        "event: now-playing\ndata: A\n\nevent: now-playing\ndata: B\n\n"
    )

    #expect(payloads == ["A", "B"])
}

@Test func eventWithoutItsBlankLineIsNotDispatched() {
    let payloads = splitterPayloads("event: now-playing\ndata: A\n")

    #expect(payloads.isEmpty)
}

@Test func trailingCarriageReturnIsDropped() {
    let payloads = splitterPayloads("event: now-playing\r\ndata: A\r\n\r\n")

    #expect(payloads == ["A"])
}

@Test func commentLinesAreIgnoredOnTheirOwnAndInsideAnEvent() {
    let payloads = splitterPayloads(
        ": keep-alive\n\nevent: now-playing\n: ping\ndata: A\n\n"
    )

    #expect(payloads == ["A"])
}

@Test func otherEventNamesAreIgnored() {
    let payloads = splitterPayloads("event: ping\ndata: X\n\nmessage without event\n\n")

    #expect(payloads.isEmpty)
}

@Test func multipleDataLinesJoinWithNewlines() {
    let payloads = splitterPayloads("event: now-playing\ndata: line1\ndata: line2\n\n")

    #expect(payloads == ["line1\nline2"])
}

@Test func fieldValueLosesOnlyOneLeadingSpace() {
    let payloads = splitterPayloads("event:now-playing\ndata:  spaced\n\n")

    #expect(payloads == [" spaced"])
}

@Test func eventTypeDoesNotLeakIntoTheNextBlock() {
    let payloads = splitterPayloads("event: now-playing\n\ndata: orphan\n\n")

    #expect(payloads.isEmpty)
}

private actor RecordingByteTransport: NowPlayingByteTransport {
    enum Behavior: Sendable {
        case bytes(String)
        case failure
        case bytesThenFailure(String)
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
            throw URLError(.notConnectedToInternet)
        case let .bytes(text):
            let data = Array(text.utf8)
            return AsyncThrowingStream { continuation in
                for byte in data {
                    continuation.yield(byte)
                }
                continuation.finish()
            }
        case let .bytesThenFailure(text):
            return failingByteStream(text)
        }
    }
}

/// Mocked connection that delivers its bytes and then drops.
private func failingByteStream(_ text: String) -> AsyncThrowingStream<UInt8, Error> {
    AsyncThrowingStream { continuation in
        for byte in text.utf8 {
            continuation.yield(byte)
        }
        continuation.finish(throwing: URLError(.networkConnectionLost))
    }
}

@Test func subscriptionYieldsDecodedDocumentsFromMockedBytes() async throws {
    let transport = RecordingByteTransport(
        behavior: .bytes(
            "event: now-playing\ndata: \(documentJSON(title: "First"))\n\n" +
            "event: now-playing\ndata: \(documentJSON(title: "Second"))\n\n"
        )
    )
    let eventsURL = try #require(URL(string: "https://mattone.example/now-playing/events"))
    let stream = NowPlayingEventStream(transport: transport)

    var titles: [String] = []
    for try await document in try await stream.documents(eventsURL: eventsURL) {
        titles.append(document.title ?? "")
    }

    #expect(titles == ["First", "Second"])
    let requests = await transport.requests
    #expect(requests.count == 1)
    #expect(requests[0].url == eventsURL)
    #expect(requests[0].value(forHTTPHeaderField: "Accept") == "text/event-stream")
}

@Test func malformedPayloadsAreSkippedAndTheStreamContinues() async throws {
    let transport = RecordingByteTransport(
        behavior: .bytes(
            "event: now-playing\ndata: {not json\n\n" +
            "event: now-playing\ndata: \(documentJSON(title: "Valid"))\n\n"
        )
    )
    let eventsURL = try #require(URL(string: "https://mattone.example/now-playing/events"))
    let stream = NowPlayingEventStream(transport: transport)

    var titles: [String] = []
    for try await document in try await stream.documents(eventsURL: eventsURL) {
        titles.append(document.title ?? "")
    }

    #expect(titles == ["Valid"])
}

@Test func transportFailureIsThrownToTheCaller() async throws {
    let transport = RecordingByteTransport(behavior: .failure)
    let eventsURL = try #require(URL(string: "https://mattone.example/now-playing/events"))
    let stream = NowPlayingEventStream(transport: transport)

    await #expect(throws: URLError.self) {
        _ = try await stream.documents(eventsURL: eventsURL)
    }
}

/// Mocked HTTP client: answers with a canned status and body; no URLSession is built.
private actor StubHTTPClient: NowPlayingHTTPClient {
    private let status: Int
    private let body: String
    private(set) var requestedURLs: [URL?] = []

    init(status: Int, body: String) {
        self.status = status
        self.body = body
    }

    func data(from url: URL) async throws -> (Data, URLResponse) {
        requestedURLs.append(url)
        return (Data(body.utf8), response(for: url))
    }

    func byteStream(for request: URLRequest) async throws -> (AsyncThrowingStream<UInt8, Error>, URLResponse) {
        requestedURLs.append(request.url)
        let data = Array(body.utf8)
        let stream = AsyncThrowingStream<UInt8, Error> { continuation in
            for byte in data {
                continuation.yield(byte)
            }
            continuation.finish()
        }
        return (stream, response(for: request.url!))
    }

    private func response(for url: URL) -> URLResponse {
        HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: nil)!
    }
}

private let eventsURL = URL(string: "https://mattone.example/now-playing/events")!

@Test func transportStreamsTheResponseBytes() async throws {
    let client = StubHTTPClient(status: 200, body: "abc")
    let transport = URLSessionNowPlayingByteTransport(client: client)

    var received: [UInt8] = []
    for try await byte in try await transport.bytes(for: URLRequest(url: eventsURL)) {
        received.append(byte)
    }

    #expect(received == Array("abc".utf8))
    #expect(await client.requestedURLs == [eventsURL])
}

@Test func transportRejectsNon2xx() async {
    let transport = URLSessionNowPlayingByteTransport(client: StubHTTPClient(status: 500, body: ""))

    await #expect(throws: URLError.self) {
        _ = try await transport.bytes(for: URLRequest(url: eventsURL))
    }
}

@Test func relayForwardsEveryByteAndFinishes() async throws {
    let source = AsyncThrowingStream<UInt8, Error> { continuation in
        for byte in "abc".utf8 {
            continuation.yield(byte)
        }
        continuation.finish()
    }

    var received: [UInt8] = []
    for try await byte in URLSessionNowPlayingByteTransport.relay(source) {
        received.append(byte)
    }

    #expect(received == Array("abc".utf8))
}

@Test func relayPropagatesAMidStreamFailure() async {
    var received: [UInt8] = []
    await #expect(throws: URLError.self) {
        for try await byte in URLSessionNowPlayingByteTransport.relay(failingByteStream("abc")) {
            received.append(byte)
        }
    }

    #expect(received == Array("abc".utf8))
}

@Test func eventStreamFailureEndsWithAnError() async throws {
    let transport = RecordingByteTransport(
        behavior: .bytesThenFailure("event: now-playing\ndata: \(documentJSON(title: "Last"))\n\n"))
    let documents = try await NowPlayingEventStream(transport: transport).documents(eventsURL: eventsURL)

    var titles: [String] = []
    await #expect(throws: URLError.self) {
        for try await document in documents {
            titles.append(document.title ?? "")
        }
    }

    #expect(titles == ["Last"])
}

@Test func documentFetchDecodesA2xxResponse() async throws {
    let url = try #require(URL(string: "https://mattone.example/now-playing.json"))
    let client = StubHTTPClient(status: 200, body: documentJSON(title: "T"))

    let document = try await NowPlayingDocument.fetch(from: url, client: client)

    #expect(document.title == "T")
    #expect(await client.requestedURLs == [url])
}

@Test func documentFetchRejectsNon2xx() async {
    let client = StubHTTPClient(status: 503, body: "")

    await #expect(throws: URLError.self) {
        _ = try await NowPlayingDocument.fetch(from: eventsURL, client: client)
    }
}
