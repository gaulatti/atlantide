import AppKit
import MediaPlayer
import XCTest
@testable import AtlantideResilience

/// Control Center publishing (gaulatti/atlantide#45). The info center and the artwork HTTP client are mocks,
/// so these tests never touch the system's now-playing state or the network.
@MainActor
final class NowPlayingInfoPublisherTests: XCTestCase {
    private let coverURL = URL(string: "https://palazzo.gaulatti.com/cover/42.png")!
    // A valid 1x1 PNG.
    private let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNkYAAAAAYAAjCB0C8AAAAASUVORK5CYII=")!

    private func makePublisher(
        responses: [URL: Data] = [:]
    ) -> (NowPlayingInfoPublisher, RecordingNowPlayingInfoSink, MockArtworkHTTPClient) {
        let sink = RecordingNowPlayingInfoSink()
        let http = MockArtworkHTTPClient(responses: responses)
        let publisher = NowPlayingInfoPublisher(center: sink, artwork: NowPlayingArtworkCache(http: http))
        return (publisher, sink, http)
    }

    func testPublishSetsTitleArtistAlbumAndLiveStream() {
        let (publisher, sink, _) = makePublisher()

        publisher.publish(NowPlaying(title: "Io domani", artist: "Marcella Bella", album: "Le mie più belle canzoni"))

        let info = sink.nowPlayingInfo
        XCTAssertEqual(info?[MPMediaItemPropertyTitle] as? String, "Io domani")
        XCTAssertEqual(info?[MPMediaItemPropertyArtist] as? String, "Marcella Bella")
        XCTAssertEqual(info?[MPMediaItemPropertyAlbumTitle] as? String, "Le mie più belle canzoni")
        XCTAssertEqual(info?[MPNowPlayingInfoPropertyIsLiveStream] as? Bool, true)
        XCTAssertNil(info?[MPMediaItemPropertyArtwork])
        XCTAssertNil(publisher.coverTask)
    }

    func testAbsentFieldsAreLeftOut() {
        let (publisher, sink, _) = makePublisher()

        publisher.publish(NowPlaying(title: "Radio Palazzo"))

        XCTAssertEqual(sink.nowPlayingInfo?[MPMediaItemPropertyTitle] as? String, "Radio Palazzo")
        XCTAssertNil(sink.nowPlayingInfo?[MPMediaItemPropertyArtist])
        XCTAssertNil(sink.nowPlayingInfo?[MPMediaItemPropertyAlbumTitle])
    }

    func testAnEmptySongClearsTheInfo() {
        let (publisher, sink, _) = makePublisher()
        publisher.publish(NowPlaying(title: "Song"))

        publisher.publish(NowPlaying())

        XCTAssertNil(sink.nowPlayingInfo)
    }

    func testClearRemovesTheInfo() {
        let (publisher, sink, _) = makePublisher()
        publisher.publish(NowPlaying(title: "Song"))

        publisher.clear()

        XCTAssertNil(sink.nowPlayingInfo)
    }

    func testCoverIsFetchedAndPublishedAsArtwork() async throws {
        let (publisher, sink, http) = makePublisher(responses: [coverURL: png])

        publisher.publish(NowPlaying(title: "Song", coverURL: coverURL))
        await publisher.coverTask?.value

        let artwork = try XCTUnwrap(sink.nowPlayingInfo?[MPMediaItemPropertyArtwork] as? MPMediaItemArtwork)
        XCTAssertNotNil(artwork.image(at: CGSize(width: 1, height: 1)))
        XCTAssertEqual(sink.nowPlayingInfo?[MPMediaItemPropertyTitle] as? String, "Song")
        let requests = await http.requests
        XCTAssertEqual(requests, [coverURL])
    }

    func testArtworkIsFetchedOncePerURL() async {
        let (publisher, _, http) = makePublisher(responses: [coverURL: png])

        publisher.publish(NowPlaying(title: "Song", coverURL: coverURL))
        await publisher.coverTask?.value
        publisher.publish(NowPlaying(title: "Song", artist: "Artist", coverURL: coverURL))
        await publisher.coverTask?.value

        let requests = await http.requests
        XCTAssertEqual(requests, [coverURL])
    }

    func testAFailedCoverFetchLeavesTheTextInfo() async {
        let (publisher, sink, _) = makePublisher()

        publisher.publish(NowPlaying(title: "Song", coverURL: coverURL))
        await publisher.coverTask?.value

        XCTAssertEqual(sink.nowPlayingInfo?[MPMediaItemPropertyTitle] as? String, "Song")
        XCTAssertNil(sink.nowPlayingInfo?[MPMediaItemPropertyArtwork])
    }

    func testAnUndecodableCoverIsDropped() async {
        let (publisher, sink, _) = makePublisher(responses: [coverURL: Data("not an image".utf8)])

        publisher.publish(NowPlaying(title: "Song", coverURL: coverURL))
        await publisher.coverTask?.value

        XCTAssertNil(sink.nowPlayingInfo?[MPMediaItemPropertyArtwork])
    }

    func testACoverArrivingAfterTheSongChangedIsDropped() async {
        let (publisher, sink, _) = makePublisher(responses: [coverURL: png])

        publisher.publish(NowPlaying(title: "First", coverURL: coverURL))
        let firstCover = publisher.coverTask
        publisher.publish(NowPlaying(title: "Second"))
        await firstCover?.value

        XCTAssertEqual(sink.nowPlayingInfo?[MPMediaItemPropertyTitle] as? String, "Second")
        XCTAssertNil(sink.nowPlayingInfo?[MPMediaItemPropertyArtwork])
    }

    func testACoverArrivingAfterClearDoesNotRepublish() async {
        let (publisher, sink, _) = makePublisher(responses: [coverURL: png])

        publisher.publish(NowPlaying(title: "Song", coverURL: coverURL))
        let cover = publisher.coverTask
        publisher.clear()
        await cover?.value

        XCTAssertNil(sink.nowPlayingInfo)
    }
}

/// Records what the publisher writes instead of `MPNowPlayingInfoCenter`.
@MainActor
private final class RecordingNowPlayingInfoSink: NowPlayingInfoSink {
    var nowPlayingInfo: [String: Any]?
}

/// A mock of the artwork HTTP seam. A URL without a response fails, like an unreachable server.
private actor MockArtworkHTTPClient: NowPlayingHTTPClient {
    private let responses: [URL: Data]
    private(set) var requests: [URL] = []

    init(responses: [URL: Data]) {
        self.responses = responses
    }

    func data(from url: URL) async throws -> Data {
        requests.append(url)
        guard let data = responses[url] else { throw URLError(.cannotConnectToHost) }
        return data
    }
}
