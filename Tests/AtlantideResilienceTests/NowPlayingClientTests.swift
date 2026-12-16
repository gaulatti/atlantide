import Foundation
import XCTest
@testable import AtlantideResilience

final class NowPlayingClientTests: XCTestCase {
    private let documentURL = URL(string: "https://palazzo.example.test/now-playing/v1/channel-1")!

    func testDecodesV1SongDocument() async throws {
        let transport = ScriptedNowPlayingHTTPClient(responses: [
            .json(
                """
                {"version":1,"station":{"name":"Radio One"},"kind":"song","title":"Caruso","artist":"Lucio Dalla","album":"Dalla","coverUrl":"https://img.example.test/caruso.jpg","startedAt":"2026-12-16T10:00:00Z","durationSeconds":212,"playbackId":"pb-1"}
                """
            ),
        ])
        let client = NowPlayingClient(client: transport)

        let document = try await client.document(at: documentURL)

        XCTAssertEqual(document, NowPlayingDocument(
            version: 1,
            kind: .song,
            title: "Caruso",
            artist: "Lucio Dalla",
            album: "Dalla",
            coverURL: URL(string: "https://img.example.test/caruso.jpg"),
            playbackId: "pb-1"
        ))
    }

    func testEveryV1KindDecodes() throws {
        let kinds: [(String, NowPlayingKind)] = [
            ("song", .song), ("spot", .spot), ("filler", .filler), ("live", .live), ("idle", .idle),
        ]
        for (raw, expected) in kinds {
            let document = try decode(#"{"version":1,"station":{"name":"S"},"kind":"\#(raw)"}"#)
            XCTAssertEqual(document.kind, expected, "kind \(raw)")
        }
    }

    func testUnknownKindReadsAsNilWithoutFailingTheDocument() throws {
        let document = try decode(#"{"version":1,"station":{"name":"S"},"kind":"interlude","title":"Kept"}"#)

        XCTAssertNil(document.kind)
        XCTAssertEqual(document.title, "Kept")
    }

    func testUnknownFieldsAreIgnored() throws {
        let document = try decode(
            #"{"version":1,"station":{"name":"S","id":7,"extra":[1,2]},"kind":"song","title":"T","futureField":{"nested":true},"artist":"A","album":null,"coverUrl":null,"playbackId":"p"}"#
        )

        XCTAssertEqual(document.title, "T")
        XCTAssertEqual(document.artist, "A")
        XCTAssertEqual(document.playbackId, "p")
    }

    func testNullsDecodeAsNil() throws {
        let document = try decode(
            #"{"version":1,"station":{"name":"S"},"kind":"idle","title":null,"artist":null,"album":null,"coverUrl":null,"playbackId":null}"#
        )

        XCTAssertEqual(document, NowPlayingDocument(version: 1, kind: .idle))
    }

    func testMissingOptionalFieldsDecodeAsNil() throws {
        let document = try decode(#"{"version":1,"station":{"name":"S"},"kind":"live"}"#)

        XCTAssertEqual(document, NowPlayingDocument(version: 1, kind: .live))
    }

    func testBlankTextAndNonWebCoverBecomeNil() throws {
        let document = try decode(
            #"{"version":1,"station":{"name":"S"},"kind":"song","title":"  ","artist":"","album":"\n","coverUrl":"javascript:alert(1)","playbackId":" "}"#
        )

        XCTAssertNil(document.title)
        XCTAssertNil(document.artist)
        XCTAssertNil(document.album)
        XCTAssertNil(document.coverURL)
        XCTAssertNil(document.playbackId)
    }

    func testAWrongTypedFieldIsDroppedAndTheRestKept() throws {
        let document = try decode(#"{"version":"one","station":{"name":"S"},"kind":"song","title":42,"artist":"A"}"#)

        XCTAssertNil(document.version)
        XCTAssertNil(document.title)
        XCTAssertEqual(document.artist, "A")
    }

    func testNoRequestIsSentWhenTheChannelHasNoNowPlayingURL() async throws {
        let transport = ScriptedNowPlayingHTTPClient(responses: [])
        let client = NowPlayingClient(client: transport)

        let document = try await client.document(at: nil)

        XCTAssertNil(document)
        let requests = await transport.requests
        XCTAssertTrue(requests.isEmpty)
    }

    func testRequestAsksForJSONFromTheChannelURL() async throws {
        let transport = ScriptedNowPlayingHTTPClient(responses: [
            .json(#"{"version":1,"station":{"name":"S"},"kind":"song","title":"T"}"#),
        ])
        let client = NowPlayingClient(client: transport)

        _ = try await client.document(at: documentURL)

        let requests = await transport.requests
        XCTAssertEqual(requests.count, 1)
        XCTAssertEqual(requests[0].url, documentURL)
        XCTAssertEqual(requests[0].value(forHTTPHeaderField: "Accept"), "application/json")
    }

    func testNonSuccessStatusThrows() async {
        let transport = ScriptedNowPlayingHTTPClient(responses: [.json("{}", status: 503)])
        let client = NowPlayingClient(client: transport)

        do {
            _ = try await client.document(at: documentURL)
            XCTFail("expected a status error")
        } catch let error as URLError {
            XCTAssertEqual(error.code, .badServerResponse)
        } catch {
            XCTFail("unexpected error \(error)")
        }
    }

    func testMergeLetsTheDocumentWinAlbumAndCoverOnly() {
        let stream = NowPlaying(
            title: "Stream Title",
            artist: "Stream Artist",
            album: "Stream Album",
            coverURL: URL(string: "https://img.example.test/stream.jpg"),
            playbackId: nil
        )
        let document = NowPlayingDocument(
            version: 1,
            kind: .song,
            title: "Document Title",
            artist: "Document Artist",
            album: "Document Album",
            coverURL: URL(string: "https://img.example.test/document.jpg"),
            playbackId: "pb-9"
        )

        let merged = NowPlaying.merge(stream: stream, document: document)

        XCTAssertEqual(merged, NowPlaying(
            title: "Stream Title",
            artist: "Stream Artist",
            album: "Document Album",
            coverURL: URL(string: "https://img.example.test/document.jpg"),
            playbackId: "pb-9"
        ))
    }

    func testMergeWithoutADocumentKeepsTheStream() {
        let stream = NowPlaying(title: "T", artist: "A", album: "B")

        XCTAssertEqual(NowPlaying.merge(stream: stream, document: nil), stream)
    }

    func testURLSessionTransportDecodesThroughTheGivenSession() async throws {
        // The session answers from StubNowPlayingURLProtocol in memory; nothing reaches the network.
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubNowPlayingURLProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let client = NowPlayingClient(client: URLSessionNowPlayingHTTPClient(session: session))

        let document = try await client.document(at: documentURL)

        XCTAssertEqual(document, NowPlayingDocument(version: 1, kind: .song, title: "Stubbed"))
    }

    private func decode(_ json: String) throws -> NowPlayingDocument {
        try JSONDecoder().decode(NowPlayingDocument.self, from: Data(json.utf8))
    }
}

/// Answers every request of a URLSession it is registered in with a fixed v1 document.
private final class StubNowPlayingURLProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let response = HTTPURLResponse(
            url: request.url!,
            statusCode: 200,
            httpVersion: nil,
            headerFields: ["Content-Type": "application/json"]
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(#"{"version":1,"station":{"name":"S"},"kind":"song","title":"Stubbed"}"#.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

private actor ScriptedNowPlayingHTTPClient: NowPlayingHTTPClient {
    enum Response: Sendable {
        case json(String, status: Int = 200)
    }

    private var responses: [Response]
    private(set) var requests: [URLRequest] = []

    init(responses: [Response]) {
        self.responses = responses
    }

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        requests.append(request)
        guard !responses.isEmpty else {
            throw URLError(.resourceUnavailable)
        }
        let response = responses.removeFirst()
        switch response {
        case let .json(body, status):
            return (
                Data(body.utf8),
                HTTPURLResponse(
                    url: request.url!,
                    statusCode: status,
                    httpVersion: nil,
                    headerFields: ["Content-Type": "application/json"]
                )!
            )
        }
    }
}
