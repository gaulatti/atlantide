import Foundation
import Testing
@testable import AtlantideResilience

@Test func splitterSplitsOnLFAndKeepsEmptyLines() {
    let lines = ServerSentLineSplitter.lines(in: bytes("first\nsecond\n\nthird\n"))

    #expect(lines == ["first", "second", "", "third"])
}

@Test func splitterDropsOneTrailingCRPerLine() {
    let lines = ServerSentLineSplitter.lines(in: bytes("a\r\n\r\nb\r\n"))

    #expect(lines == ["a", "", "b"])
    #expect(ServerSentLineSplitter.lines(in: bytes("a\r\r\n")) == ["a\r"])
}

@Test func splitterNeverEmitsAnUnterminatedLine() {
    #expect(ServerSentLineSplitter.lines(in: bytes("a\nb")) == ["a"])
}

@Test func blankLineDispatchesANowPlayingEvent() async throws {
    let payloads = try await collect(
        body: "event: now-playing\ndata: {\"album\":\"Blue Hour\"}\n\n"
    )

    #expect(payloads.count == 1)
    let document = try JSONDecoder().decode(NowPlayingDocument.self, from: payloads[0])
    #expect(document.album == "Blue Hour")
}

@Test func crlfFramedEventDispatches() async throws {
    let payloads = try await collect(
        body: "event: now-playing\r\ndata: {\"album\":\"CRLF\"}\r\n\r\n"
    )

    #expect(payloads.map { String(decoding: $0, as: UTF8.self) } == ["{\"album\":\"CRLF\"}"])
}

@Test func blankLinesSeparateEventsSoEachOneDispatches() async throws {
    let payloads = try await collect(
        body: "event: now-playing\ndata: {\"album\":\"One\"}\n\nevent: now-playing\ndata: {\"album\":\"Two\"}\n\n"
    )

    let albums = try payloads.map { try JSONDecoder().decode(NowPlayingDocument.self, from: $0).album }
    #expect(albums == ["One", "Two"])
}

@Test func eventWithoutItsBlankLineIsNotDispatched() async throws {
    let payloads = try await collect(body: "event: now-playing\ndata: {\"album\":\"Pending\"}\n")

    #expect(payloads.isEmpty)
}

@Test func otherEventNamesAndCommentsAreIgnored() async throws {
    let payloads = try await collect(
        body: ": keepalive\n\nevent: heartbeat\ndata: {}\n\n: comment\nevent: now-playing\ndata: {\"album\":\"Kept\"}\n\n"
    )

    #expect(payloads.count == 1)
    let document = try JSONDecoder().decode(NowPlayingDocument.self, from: payloads[0])
    #expect(document.album == "Kept")
}

@Test func multipleDataLinesJoinWithNewlines() async throws {
    let payloads = try await collect(
        body: "event: now-playing\ndata: {\ndata: \"album\":\"Joined\"}\n\n"
    )

    let document = try JSONDecoder().decode(NowPlayingDocument.self, from: try #require(payloads.first))
    #expect(document.album == "Joined")
}

@Test func transportFailureIsThrownBeforeAnyPayload() async throws {
    let transport = StubEventTransport(body: [], openError: URLError(.cannotConnectToHost))

    await #expect(throws: URLError.self) {
        _ = try await NowPlayingEventStream.payloads(
            eventsURL: try #require(URL(string: "https://device.example/now-playing/events")),
            transport: transport
        )
    }
}

@Test func streamErrorMidEventIsThrownToTheConsumer() async throws {
    let transport = StubEventTransport(body: bytes("event: now-playing\ndata: {\"album\":\"X\"}\n"), streamError: URLError(.networkConnectionLost))
    let sequence = try await NowPlayingEventStream.payloads(
        eventsURL: try #require(URL(string: "https://device.example/now-playing/events")),
        transport: transport
    )

    await #expect(throws: URLError.self) {
        for try await _ in sequence {}
    }
}

/// Runs the splitter and dispatcher over `body` through a mocked transport and collects the payloads.
private func collect(body: String) async throws -> [Data] {
    let transport = StubEventTransport(body: bytes(body))
    let sequence = try await NowPlayingEventStream.payloads(
        eventsURL: try #require(URL(string: "https://device.example/now-playing/events")),
        transport: transport
    )
    var payloads: [Data] = []
    for try await payload in sequence {
        payloads.append(payload)
    }
    return payloads
}

private func bytes(_ text: String) -> [UInt8] {
    Array(text.utf8)
}

/// A transport that replays a fixed byte body, or fails to open or mid-stream.
private struct StubEventTransport: NowPlayingEventTransport {
    let body: [UInt8]
    var openError: (any Error)?
    var streamError: (any Error)?

    init(body: [UInt8], openError: (any Error)? = nil, streamError: (any Error)? = nil) {
        self.body = body
        self.openError = openError
        self.streamError = streamError
    }

    func bytes(for url: URL) async throws -> AsyncThrowingStream<UInt8, any Error> {
        if let openError { throw openError }
        let body = self.body
        let streamError = self.streamError
        return AsyncThrowingStream { continuation in
            for byte in body {
                continuation.yield(byte)
            }
            if let streamError {
                continuation.finish(throwing: streamError)
            } else {
                continuation.finish()
            }
        }
    }
}
