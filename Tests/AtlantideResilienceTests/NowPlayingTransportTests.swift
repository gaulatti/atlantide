import Foundation
import Testing
@testable import AtlantideResilience

private let request = URLRequest(url: URL(string: "https://media.invalid/now-playing/events")!)

private func httpResponse(status: Int) -> URLResponse {
    HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
}

/// A transport over a fake byte fetch: the given bytes arrive, then the source ends or fails.
private func fakeTransport(
    response: URLResponse,
    body: String = "",
    streamFailure: URLError? = nil
) -> URLSessionNowPlayingEventTransport {
    URLSessionNowPlayingEventTransport { (_: URLRequest) -> (AsyncThrowingStream<UInt8, Error>, URLResponse) in
        let bytes = AsyncThrowingStream<UInt8, Error> { continuation in
            body.utf8.forEach { continuation.yield($0) }
            continuation.finish(throwing: streamFailure)
        }
        return (bytes, response)
    }
}

@Test func successfulResponseYieldsEveryByteIncludingBlankLines() async throws {
    let text = "event: now-playing\ndata: {}\n\n"
    let transport = fakeTransport(response: httpResponse(status: 200), body: text)

    var received: [UInt8] = []
    for try await byte in try await transport.events(for: request) {
        received.append(byte)
    }

    #expect(received == Array(text.utf8))
}

@Test func nonSuccessStatusThrowsBadServerResponse() async {
    let transport = fakeTransport(response: httpResponse(status: 503))

    await #expect(throws: URLError(.badServerResponse)) {
        _ = try await transport.events(for: request)
    }
}

@Test func aResponseThatIsNotHTTPThrowsBadServerResponse() async {
    let response = URLResponse(url: request.url!, mimeType: nil, expectedContentLength: 0, textEncodingName: nil)
    let transport = fakeTransport(response: response)

    await #expect(throws: URLError(.badServerResponse)) {
        _ = try await transport.events(for: request)
    }
}

@Test func aFailedFetchSurfacesAsAThrownError() async {
    let transport = URLSessionNowPlayingEventTransport {
        (_: URLRequest) -> (AsyncThrowingStream<UInt8, Error>, URLResponse) in
        throw URLError(.notConnectedToInternet)
    }

    await #expect(throws: URLError(.notConnectedToInternet)) {
        _ = try await transport.events(for: request)
    }
}

@Test func aFailureMidStreamIsThrownAfterTheBytesAlreadyReceived() async throws {
    let transport = fakeTransport(
        response: httpResponse(status: 200),
        body: "data",
        streamFailure: URLError(.networkConnectionLost)
    )
    let events = try await transport.events(for: request)

    var received: [UInt8] = []
    await #expect(throws: URLError(.networkConnectionLost)) {
        for try await byte in events {
            received.append(byte)
        }
    }

    #expect(received == Array("data".utf8))
}

@Test func cancellingTheConsumerClosesTheByteSource() async throws {
    let (source, continuation) = AsyncThrowingStream<UInt8, Error>.makeStream()
    let (terminations, terminated) = AsyncStream<Void>.makeStream()
    continuation.onTermination = { _ in terminated.yield() }
    let response = httpResponse(status: 200)
    let transport = URLSessionNowPlayingEventTransport { (_: URLRequest) in (source, response) }
    let events = try await transport.events(for: request)
    let consumer = Task {
        for try await _ in events {}
    }

    consumer.cancel()

    var iterator = terminations.makeAsyncIterator()
    #expect(await iterator.next() != nil)
}

private actor RecordingByteSession: NowPlayingByteSession {
    private(set) var requests: [URLRequest] = []

    func bytes(
        for request: URLRequest,
        delegate: (any URLSessionTaskDelegate)?
    ) async throws -> (AsyncThrowingStream<UInt8, Error>, URLResponse) {
        requests.append(request)
        let bytes = AsyncThrowingStream<UInt8, Error> { continuation in
            "data".utf8.forEach { continuation.yield($0) }
            continuation.finish()
        }
        return (bytes, httpResponse(status: 200))
    }
}

@Test func theSessionTransportAsksItsSessionForTheBytesOfTheRequest() async throws {
    let session = RecordingByteSession()
    let transport = URLSessionNowPlayingEventTransport(session: session)

    var received: [UInt8] = []
    for try await byte in try await transport.events(for: request) {
        received.append(byte)
    }

    #expect(received == Array("data".utf8))
    #expect(await session.requests == [request])
}
