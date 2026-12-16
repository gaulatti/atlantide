import AVFoundation
import Foundation
import XCTest
@testable import AtlantideResilience

final class NowPlayingClientTests: XCTestCase {
    private let documentURL = URL(string: "https://palazzo.invalid/now-playing.json")!

    func testDecodesAVersion1Document() async {
        let transport = ScriptedNowPlayingTransport(body:
            #"{"version":1,"station":{"name":"Radio"},"kind":"song","title":"Title","artist":"Artist","album":"Album","coverUrl":"https://img.invalid/c.jpg","playbackId":"pb-1"}"#
        )

        let document = await NowPlayingClient(transport: transport).document(at: documentURL)

        XCTAssertEqual(document?.nowPlaying, NowPlaying(
            title: "Title",
            artist: "Artist",
            album: "Album",
            coverURL: URL(string: "https://img.invalid/c.jpg"),
            playbackId: "pb-1"
        ))
        let requests = await transport.requests
        XCTAssertEqual(requests.map(\.url), [documentURL])
        XCTAssertEqual(requests.first?.value(forHTTPHeaderField: "Accept"), "application/json")
        XCTAssertEqual(requests.first?.cachePolicy, .reloadIgnoringLocalCacheData)
    }

    func testUnknownFieldsAreIgnored() async {
        let transport = ScriptedNowPlayingTransport(body:
            #"{"version":1,"title":"Title","startedAt":"2026-12-16T10:00:00Z","durationSeconds":212,"future":{"nested":[1]}}"#
        )

        let document = await NowPlayingClient(transport: transport).document(at: documentURL)

        XCTAssertEqual(document, NowPlayingDocument(version: 1, title: "Title"))
    }

    func testNullsAndAbsentFieldsAreNil() async {
        for body in [
            #"{"version":1,"title":null,"artist":null,"album":null,"coverUrl":null,"playbackId":null}"#,
            #"{"version":1}"#,
        ] {
            let transport = ScriptedNowPlayingTransport(body: body)

            let document = await NowPlayingClient(transport: transport).document(at: documentURL)

            XCTAssertEqual(document, NowPlayingDocument(version: 1), body)
            XCTAssertEqual(document?.nowPlaying, NowPlaying(), body)
        }
    }

    func testBlankTextAndANonWebCoverAreLeftOut() {
        let document = NowPlayingDocument(version: 1, title: " ", album: "", coverUrl: "file:///private/c.jpg")

        XCTAssertEqual(document.nowPlaying, NowPlaying())
    }

    func testAnythingButAVersion1DocumentIsIgnored() async {
        for body in [#"{"version":2,"title":"T"}"#, #"{"title":"T"}"#, #"{"version":null}"#, "not json"] {
            let transport = ScriptedNowPlayingTransport(body: body)

            let document = await NowPlayingClient(transport: transport).document(at: documentURL)

            XCTAssertNil(document, body)
        }
    }

    func testAFailedRequestOrStatusYieldsNil() async {
        for transport in [
            ScriptedNowPlayingTransport(body: #"{"version":1}"#, status: 503),
            ScriptedNowPlayingTransport(body: nil),
        ] {
            let document = await NowPlayingClient(transport: transport).document(at: documentURL)

            XCTAssertNil(document)
        }
    }

    func testNoRequestIsSentWithoutANowPlayingURL() async {
        let transport = ScriptedNowPlayingTransport(body: #"{"version":1}"#)

        let document = await NowPlayingClient(transport: transport).document(at: nil)

        XCTAssertNil(document)
        let requests = await transport.requests
        XCTAssertTrue(requests.isEmpty)
    }

    func testTheDocumentWinsAlbumAndCoverAndFillsTheGaps() {
        let stream = NowPlaying(
            title: "Stream Title",
            album: "Stream Album",
            coverURL: URL(string: "https://img.invalid/stream.jpg")
        )
        let document = NowPlayingDocument(
            version: 1,
            title: "Document Title",
            artist: "Document Artist",
            album: "Document Album",
            coverUrl: "https://img.invalid/document.jpg",
            playbackId: "pb-9"
        )

        XCTAssertEqual(stream.merging(document), NowPlaying(
            title: "Stream Title",
            artist: "Document Artist",
            album: "Document Album",
            coverURL: URL(string: "https://img.invalid/document.jpg"),
            playbackId: "pb-9"
        ))
        XCTAssertEqual(stream.merging(NowPlayingDocument(version: 1)), stream)
        XCTAssertEqual(stream.merging(nil), stream)
    }

    func testADocumentForAnotherPlaybackIdentifierIsNotMerged() {
        let stream = NowPlaying(title: "Title", playbackId: "pb-2")
        let document = NowPlayingDocument(version: 1, album: "Previous Album", playbackId: "pb-1")

        XCTAssertEqual(stream.merging(document), stream)
    }

    @MainActor
    func testEachMetadataChangeFetchesOnceAndPublishesTheMerge() async {
        let transport = ScriptedNowPlayingTransport(body: #"{"version":1,"album":"Album"}"#)
        var values: [NowPlaying] = []
        let session = NowPlayingSession(
            documentURL: documentURL,
            client: NowPlayingClient(transport: transport),
            onTitle: { _ in },
            onNowPlaying: { values.append($0) }
        )

        session.receive([streamTitle("A - One")])
        await session.drain()
        session.receive([streamTitle("A - One")])
        await session.drain()

        XCTAssertEqual(values, [
            NowPlaying(title: "One", artist: "A"),
            NowPlaying(title: "One", artist: "A", album: "Album"),
            NowPlaying(title: "One", artist: "A", album: "Album"),
        ])
        var requests = await transport.requests
        XCTAssertEqual(requests.count, 1)

        session.receive([streamTitle("B - Two")])
        await session.drain()

        XCTAssertEqual(values.dropFirst(3), [
            NowPlaying(title: "Two", artist: "B"),
            NowPlaying(title: "Two", artist: "B", album: "Album"),
        ])
        requests = await transport.requests
        XCTAssertEqual(requests.count, 2)
    }

    @MainActor
    func testADocumentArrivingAfterInvalidationIsDiscarded() async {
        let transport = ScriptedNowPlayingTransport(body: #"{"version":1,"album":"Album"}"#)
        var values: [NowPlaying] = []
        var session: NowPlayingSession?
        session = NowPlayingSession(
            documentURL: documentURL,
            client: NowPlayingClient(transport: transport),
            onTitle: { _ in },
            // The stream's own value is delivered just before the lookup starts.
            onNowPlaying: { value in
                values.append(value)
                Task { session?.invalidate() }
            }
        )

        session?.receive([streamTitle("A - One")])
        await session?.drain()
        for _ in 0..<100 { await Task.yield() }

        XCTAssertEqual(values, [NowPlaying(title: "One", artist: "A")])
    }

    private func streamTitle(_ value: String) -> AVMetadataItem {
        let item = AVMutableMetadataItem()
        item.identifier = .icyMetadataStreamTitle
        item.value = value as NSString
        return item
    }
}

/// Answers every request with the given body and status; a nil body is a transport failure.
private actor ScriptedNowPlayingTransport: NowPlayingHTTPClient {
    private let body: String?
    private let status: Int
    private(set) var requests: [URLRequest] = []

    init(body: String?, status: Int = 200) {
        self.body = body
        self.status = status
    }

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        requests.append(request)
        guard let body else { throw URLError(.notConnectedToInternet) }
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
        return (Data(body.utf8), response)
    }
}
