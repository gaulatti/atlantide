import Foundation
import XCTest
@testable import AtlantideResilience

private struct MockNowPlayingTransport: NowPlayingHTTPTransport {
    let dataValue: Data
    let response: URLResponse
    let counter: CallCounter
    func data(from url: URL) async throws -> (Data, URLResponse) { counter.count += 1; return (dataValue, response) }
}
private final class CallCounter: @unchecked Sendable { var count = 0 }

final class NowPlayingClientTests: XCTestCase {
    func testV1SchemaUnknownFieldsAndNullsDecode() async throws {
        let payload = #"{"version":1,"station":{"name":"Palazzo"},"kind":"song","title":"Io domani","artist":"Marcella Bella","album":null,"coverUrl":null,"startedAt":"2026-12-15T21:04:05Z","durationSeconds":214.3,"playbackId":"song-42","futureField":{"x":1}}"#
        let url = URL(string: "https://example.test/now-playing.json")!
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
        let counter = CallCounter()
        let client = NowPlayingClient(transport: MockNowPlayingTransport(dataValue: Data(payload.utf8), response: response, counter: counter))
        let value = try await client.fetch(nowPlayingUrl: url)
        XCTAssertEqual(value?.version, 1)
        XCTAssertEqual(value?.nowPlaying?.title, "Io domani")
        XCTAssertNil(value?.album)
        XCTAssertNil(value?.coverURL)
        XCTAssertNotNil(value?.startedAt)
        XCTAssertEqual(value?.nowPlaying?.playbackId, "song-42")
        XCTAssertEqual(counter.count, 1)
    }

    func testNullableV1FieldsDecodeNull() throws {
        let payload = Data(#"{"version":1,"station":{"name":"Palazzo"},"kind":"idle","title":null,"artist":null,"album":null,"coverUrl":null,"startedAt":null,"durationSeconds":null,"playbackId":null}"#.utf8)
        let document = try JSONDecoder().decode(NowPlayingDocument.self, from: payload)
        XCTAssertNil(document.nowPlaying?.title)
        XCTAssertNil(document.nowPlaying?.artist)
        XCTAssertNil(document.album)
        XCTAssertNil(document.coverURL)
        XCTAssertNil(document.startedAt)
        XCTAssertNil(document.durationSeconds)
        XCTAssertNil(document.playbackId)
    }

    func testAbsentURLMakesNoTransportRequest() async throws {
        let url = URL(string: "https://example.test/now-playing.json")!
        let counter = CallCounter()
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
        let client = NowPlayingClient(transport: MockNowPlayingTransport(dataValue: Data(), response: response, counter: counter))
        let result = try await client.fetch(nowPlayingUrl: nil)
        XCTAssertNil(result)
        XCTAssertEqual(counter.count, 0)
    }

    func testDocumentMergeKeepsStreamTitleAndPrefersDocumentAlbumAndCover() throws {
        let data = Data(#"{"version":1,"station":{"name":"Palazzo"},"kind":"song","title":"JSON title","artist":"JSON artist","album":"JSON album","coverUrl":"https://example.test/json.jpg"}"#.utf8)
        let document = try JSONDecoder().decode(NowPlayingDocument.self, from: data)
        let stream = NowPlaying(title: "Stream title", artist: "Stream artist", album: "Stream album", coverURL: URL(string: "https://example.test/stream.jpg"))
        XCTAssertEqual(NowPlaying.merging(stream: stream, document: document), NowPlaying(title: "Stream title", artist: "Stream artist", album: "JSON album", coverURL: URL(string: "https://example.test/json.jpg")))
    }

    func testPresentationUpdatePreservesExistingRawStreamTitleWhilePublishingStructuredValues() throws {
        let payload = Data(#"{"version":1,"station":{"name":"Palazzo"},"kind":"song","album":"JSON album"}"#.utf8)
        let document = try JSONDecoder().decode(NowPlayingDocument.self, from: payload)
        let current = NowPlayingPresentationSnapshot(streamTitle: "Marcella Bella - Io domani", nowPlaying: nil)
        let updated = NowPlayingPresentationUpdate.apply(streamTitle: nil, stream: NowPlaying(title: "Io domani", artist: "Marcella Bella"), document: document, to: current)
        XCTAssertEqual(updated.streamTitle, "Marcella Bella - Io domani")
        XCTAssertEqual(updated.nowPlaying?.title, "Io domani")
        XCTAssertEqual(updated.nowPlaying?.album, "JSON album")
    }

    func testSpotUpdateReplacesStreamFieldsSoPreviousArtistDoesNotSurvive() throws {
        let document = try JSONDecoder().decode(NowPlayingDocument.self, from: Data(#"{"version":1,"station":{"name":"Palazzo"},"kind":"spot","album":"Document album"}"#.utf8))
        let song = NowPlayingPresentationUpdate.apply(streamTitle: "Marcella Bella - Io domani", stream: NowPlaying(title: "Io domani", artist: "Marcella Bella"), document: nil, to: NowPlayingPresentationSnapshot(streamTitle: nil, nowPlaying: nil))
        let spot = NowPlayingPresentationUpdate.apply(streamTitle: "Palazzo", stream: NowPlaying(title: "Palazzo"), document: document, to: song)
        XCTAssertEqual(spot.streamTitle, "Palazzo")
        XCTAssertEqual(spot.nowPlaying, NowPlaying(title: "Palazzo", album: "Document album"))
    }

    func testNilStreamKeepsCurrentValuesAndNilStreamTitleKeepsRawTitle() {
        let current = NowPlayingPresentationSnapshot(streamTitle: "Raw title", nowPlaying: NowPlaying(title: "Song", artist: "Artist"))
        let next = NowPlayingPresentationUpdate.apply(streamTitle: nil, stream: nil, document: nil, to: current)
        XCTAssertEqual(next, current)
    }
}
