import Foundation
import Testing
@testable import AtlantideResilience

/// Answers requests for one stub host without touching the network.
private final class NowPlayingStubProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var responder: (@Sendable (URLRequest) -> (status: Int, body: Data))?
    nonisolated(unsafe) static var seenAccept: String?

    override class func canInit(with request: URLRequest) -> Bool {
        request.url?.host == "now-playing.stub.invalid"
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        Self.seenAccept = request.value(forHTTPHeaderField: "Accept")
        let (status, body) = Self.responder?(request) ?? (500, Data())
        let response = HTTPURLResponse(
            url: request.url!,
            statusCode: status,
            httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "text/event-stream"]
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

private func stubSession() -> URLSession {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [NowPlayingStubProtocol.self]
    return URLSession(configuration: configuration)
}

private let stubEventsURL = URL(string: "https://now-playing.stub.invalid/now-playing/events")!
private let stubDocumentURL = URL(string: "https://now-playing.stub.invalid/now-playing.json")!

@Suite(.serialized) struct NowPlayingTransportTests {
    @Test func urlSessionBytesKeepBlankLinesAndDeliverTheNowPlayingEvent() async throws {
        let body = "event: now-playing\ndata: {\"album\":\"Streamed\"}\n\n"
        NowPlayingStubProtocol.responder = { _ in (200, Data(body.utf8)) }
        let transport = URLSessionNowPlayingTransport(session: stubSession())

        let bytes = try await transport.eventBytes(from: stubEventsURL)
        var received: [UInt8] = []
        for try await byte in bytes {
            received.append(byte)
        }
        var parser = ServerSentEventParser()
        let events = received.flatMap { parser.append($0) }

        #expect(received == Array(body.utf8))
        #expect(events == [ServerSentEvent(name: "now-playing", data: "{\"album\":\"Streamed\"}")])
        #expect(NowPlayingStubProtocol.seenAccept == "text/event-stream")
    }

    @Test func urlSessionEventStreamRejectsHTTPErrors() async throws {
        NowPlayingStubProtocol.responder = { _ in (503, Data()) }
        let transport = URLSessionNowPlayingTransport(session: stubSession())

        await #expect(throws: URLError.self) {
            _ = try await transport.eventBytes(from: stubEventsURL)
        }
    }

    @Test func urlSessionDocumentFetchReturnsTheBodyAndRejectsHTTPErrors() async throws {
        let json = #"{"album":"Polled"}"#
        NowPlayingStubProtocol.responder = { _ in (200, Data(json.utf8)) }
        let transport = URLSessionNowPlayingTransport(session: stubSession())

        let data = try await transport.document(from: stubDocumentURL)
        #expect(try NowPlayingDocument.decode(data).album == "Polled")

        NowPlayingStubProtocol.responder = { _ in (404, Data()) }
        await #expect(throws: URLError.self) {
            _ = try await transport.document(from: stubDocumentURL)
        }
    }
}
