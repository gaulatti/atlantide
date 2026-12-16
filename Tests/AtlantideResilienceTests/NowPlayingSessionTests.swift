import Foundation
import MediaPlayer
import XCTest
@testable import AtlantideResilience

@MainActor
final class NowPlayingSessionTests: XCTestCase {
    private let stream = URL(string: "https://palazzo.example.test/hls/stream.m3u8")!
    private let documentURL = URL(string: "https://palazzo.example.test/now-playing")!

    // Lazy: built on first use inside a main-actor test, not by XCTest's nonisolated initializer.
    private lazy var sink = SessionSink()
    private let transport = GatedDocumentClient()
    private var failures: [any Error] = []
    private var titles: [String?] = []
    private var songs: [NowPlaying] = []

    func testTheDocumentOfTheSourceReachesThePublishedSong() async throws {
        let session = makeSession()
        let playback = session.begin(streamURL: stream, channelID: "c", documentURL: source)

        receive(session, "Caruso", playback)
        try await waitUntil { self.songs.count == 1 }

        XCTAssertEqual(titles, ["Caruso"])
        XCTAssertEqual(songs.first?.album, "Dalla")
        XCTAssertEqual(published?[MPMediaItemPropertyAlbumTitle] as? String, "Dalla")
        let urls = await transport.urls
        XCTAssertEqual(urls, [documentURL])
    }

    func testRestartOrRetryOfTheSameStreamKeepsItsSource() async throws {
        let session = makeSession()
        _ = session.begin(streamURL: stream, channelID: "c", documentURL: source)
        session.end()

        let restarted = session.begin(streamURL: stream, channelID: "c", documentURL: nil)
        receive(session, "Caruso", restarted)
        try await waitUntil { self.songs.count == 1 }

        XCTAssertEqual(songs.first?.album, "Dalla")
    }

    func testAnotherStreamOrChannelDoesNotInheritTheSource() async throws {
        let session = makeSession()
        _ = session.begin(streamURL: stream, channelID: "c", documentURL: source)
        let otherChannel = session.begin(streamURL: stream, channelID: "d", documentURL: nil)
        receive(session, "One", otherChannel)
        try await waitUntil { self.songs.count == 1 }

        _ = session.begin(streamURL: stream, channelID: "c", documentURL: source)
        let otherStream = session.begin(streamURL: documentURL, channelID: "c", documentURL: nil)
        receive(session, "Two", otherStream)
        try await waitUntil { self.songs.count == 2 }

        let urls = await transport.urls
        XCTAssertTrue(urls.isEmpty)
    }

    func testMetadataParsedAfterTheStopIsNotRepublished() {
        let session = makeSession()
        let playback = session.begin(streamURL: stream, channelID: "c", documentURL: source)
        session.end()

        receive(session, "Old song", playback)

        XCTAssertTrue(titles.isEmpty)
        XCTAssertNil(published)
    }

    func testMetadataOfAReplacedPlaybackDoesNotReachTheNextStream() {
        let session = makeSession()
        let old = session.begin(streamURL: stream, channelID: "c", documentURL: source)
        _ = session.begin(streamURL: documentURL, channelID: "d", documentURL: nil)

        receive(session, "Old song", old)

        XCTAssertTrue(titles.isEmpty)
        XCTAssertNil(published)
    }

    func testADocumentArrivingAfterTheStopIsDropped() async throws {
        let session = makeSession()
        await transport.hold()
        let playback = session.begin(streamURL: stream, channelID: "c", documentURL: source)
        receive(session, "Old song", playback)
        try await waitUntil { await self.transport.urls.count == 1 }

        session.end()
        await transport.release()
        try await Task.sleep(nanoseconds: 20_000_000)

        XCTAssertTrue(songs.isEmpty)
        XCTAssertNil(published)
    }

    func testAStopDuringTheURLLookupSendsNoRequest() async throws {
        let session = makeSession()
        let playback = session.begin(streamURL: stream, channelID: "c") { [documentURL] in
            session.end()
            return documentURL
        }

        receive(session, "Old song", playback)
        try await Task.sleep(nanoseconds: 20_000_000)

        XCTAssertNil(published)
        let urls = await transport.urls
        XCTAssertTrue(urls.isEmpty)
    }

    func testRepeatsAndEmptyBatchesFetchNothingMore() async throws {
        let session = makeSession()
        let playback = session.begin(streamURL: stream, channelID: "c", documentURL: source)

        receive(session, "Caruso", playback)
        receive(session, "Caruso", playback)
        receive(session, nil, playback)
        try await waitUntil { self.songs.count == 1 }

        XCTAssertEqual(titles, ["Caruso"])
        let urls = await transport.urls
        XCTAssertEqual(urls.count, 1)
    }

    func testAFailedDocumentPublishesTheStreamSongAndIsReported() async throws {
        let session = makeSession()
        await transport.fail()
        let playback = session.begin(streamURL: stream, channelID: "c", documentURL: source)

        receive(session, "Caruso", playback)
        try await waitUntil { self.songs.count == 1 }

        XCTAssertEqual(published?[MPMediaItemPropertyTitle] as? String, "Caruso")
        XCTAssertEqual(failures.count, 1)
    }

    // MARK: - Helpers

    private var source: NowPlayingURLSource {
        { [documentURL] in documentURL }
    }

    private var published: [String: Any]? {
        sink.values.last ?? nil
    }

    private func makeSession() -> NowPlayingSession {
        NowPlayingSession(
            client: NowPlayingClient(client: transport),
            publisher: NowPlayingInfoPublisher(sink: sink, fetcher: NoArtworkFetcher()),
            reportFailure: { self.failures.append($0) }
        )
    }

    private func receive(_ session: NowPlayingSession, _ title: String?, _ playback: NowPlayingSession.Playback) {
        session.receive(
            NowPlayingParseResult(streamTitle: title, nowPlaying: NowPlaying(title: title)),
            for: playback,
            onStreamTitle: { self.titles.append($0) },
            onSong: { self.songs.append($0) }
        )
    }

    private func waitUntil(_ condition: () async -> Bool) async throws {
        for _ in 0..<500 {
            if await condition() { return }
            try await Task.sleep(nanoseconds: 2_000_000)
        }
        XCTFail("condition not met in time")
    }
}

@MainActor
private final class SessionSink: NowPlayingInfoSink {
    private(set) var values: [[String: Any]?] = []

    func setNowPlayingInfo(_ info: [String: Any]?) {
        values.append(info)
    }
}

private struct NoArtworkFetcher: NowPlayingArtworkFetching {
    func imageData(for url: URL) async throws -> Data {
        throw URLError(.resourceUnavailable)
    }
}

/// Answers in memory with one document; it can hold the answer back or fail.
private actor GatedDocumentClient {
    private(set) var urls: [URL] = []
    private var held = false
    private var failing = false
    private var waiting: CheckedContinuation<Void, Never>?

    func hold() { held = true }
    func fail() { failing = true }

    func release() {
        held = false
        waiting?.resume()
        waiting = nil
    }

    func respond(to request: URLRequest) async throws -> (Data, URLResponse) {
        urls.append(request.url!)
        if held {
            await withCheckedContinuation { waiting = $0 }
        }
        if failing { throw URLError(.timedOut) }
        return (
            Data(#"{"version":1,"album":"Dalla"}"#.utf8),
            HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
        )
    }
}

extension GatedDocumentClient: NowPlayingHTTPClient {
    nonisolated func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        try await respond(to: request)
    }
}
