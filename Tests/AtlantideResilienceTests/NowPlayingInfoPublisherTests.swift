import Foundation
import MediaPlayer
import XCTest
@testable import AtlantideResilience

@MainActor
final class NowPlayingInfoPublisherTests: XCTestCase {
    private static let onePixelPNG = Data(base64Encoded:
        "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNkYAAAAAYAAjCB0C8AAAAASUVORK5CYII="
    )!

    func testPublishSetsTitleArtistAlbumAndLiveStream() async throws {
        let sink = RecordingNowPlayingSink()
        let publisher = NowPlayingInfoPublisher(sink: sink, artwork: ScriptedArtworkLoader())

        await publisher.publish(NowPlaying(title: "Song", artist: "Band", album: "Record"))?.value

        let info = try XCTUnwrap(sink.lastInfo)
        XCTAssertEqual(info[MPMediaItemPropertyTitle] as? String, "Song")
        XCTAssertEqual(info[MPMediaItemPropertyArtist] as? String, "Band")
        XCTAssertEqual(info[MPMediaItemPropertyAlbumTitle] as? String, "Record")
        XCTAssertEqual(info[MPNowPlayingInfoPropertyIsLiveStream] as? Bool, true)
    }

    func testAbsentFieldsAreLeftOutOfTheInfo() async {
        let sink = RecordingNowPlayingSink()
        let publisher = NowPlayingInfoPublisher(sink: sink, artwork: ScriptedArtworkLoader())

        await publisher.publish(NowPlaying(title: "Only Title"))?.value

        let info = sink.lastInfo ?? [:]
        XCTAssertEqual(info[MPMediaItemPropertyTitle] as? String, "Only Title")
        XCTAssertNil(info[MPMediaItemPropertyArtist])
        XCTAssertNil(info[MPMediaItemPropertyAlbumTitle])
        XCTAssertNil(info[MPMediaItemPropertyArtwork])
        XCTAssertEqual(info[MPNowPlayingInfoPropertyIsLiveStream] as? Bool, true)
    }

    func testCoverIsFetchedOnceForARepeatedURLAndSetAsArtwork() async {
        let sink = RecordingNowPlayingSink()
        let loader = ScriptedArtworkLoader(responses: [Self.onePixelPNG])
        let publisher = NowPlayingInfoPublisher(sink: sink, artwork: loader)
        let cover = NowPlaying(title: "Song", coverURL: URL(string: "https://img.invalid/cover.png"))

        await publisher.publish(cover)?.value
        await publisher.publish(cover)?.value

        let fetched = await loader.fetchedURLs
        XCTAssertEqual(fetched, [URL(string: "https://img.invalid/cover.png")!])
        XCTAssertNotNil(sink.lastInfo?[MPMediaItemPropertyArtwork])
    }

    func testFailedCoverFetchIsRetriedOnTheNextPublish() async {
        let sink = RecordingNowPlayingSink()
        let loader = ScriptedArtworkLoader(responses: [nil, Self.onePixelPNG])
        let publisher = NowPlayingInfoPublisher(sink: sink, artwork: loader)
        let cover = NowPlaying(title: "Song", coverURL: URL(string: "https://img.invalid/retry.png"))

        await publisher.publish(cover)?.value
        XCTAssertNil(sink.lastInfo?[MPMediaItemPropertyArtwork])
        await publisher.publish(cover)?.value

        let fetched = await loader.fetchedURLs
        XCTAssertEqual(fetched.count, 2)
        XCTAssertNotNil(sink.lastInfo?[MPMediaItemPropertyArtwork])
    }

    func testPublishWithoutCoverNeverFetchesArtwork() async {
        let loader = ScriptedArtworkLoader()
        let publisher = NowPlayingInfoPublisher(sink: RecordingNowPlayingSink(), artwork: loader)

        await publisher.publish(NowPlaying(title: "No Cover", artist: "Band"))?.value

        let fetched = await loader.fetchedURLs
        XCTAssertEqual(fetched, [])
    }

    func testClearEmptiesTheSystemInfo() async {
        let sink = RecordingNowPlayingSink()
        let publisher = NowPlayingInfoPublisher(sink: sink, artwork: ScriptedArtworkLoader())
        await publisher.publish(NowPlaying(title: "Song"))?.value

        publisher.clear()

        XCTAssertEqual(sink.clearCount, 1)
        XCTAssertNil(sink.lastInfo)
    }

    func testCachedCoverIsPublishedWithTheTextSoItDoesNotFlicker() async {
        let sink = RecordingNowPlayingSink()
        let publisher = NowPlayingInfoPublisher(sink: sink, artwork: ScriptedArtworkLoader(responses: [Self.onePixelPNG]))
        let cover = NowPlaying(title: "Song", coverURL: URL(string: "https://img.invalid/cover.png"))
        await publisher.publish(cover)?.value

        let follow = publisher.publish(cover)

        XCTAssertNil(follow)
        XCTAssertNotNil(sink.lastInfo?[MPMediaItemPropertyArtwork])
    }

    func testCoverArrivingAfterClearDoesNotRepublish() async {
        let sink = RecordingNowPlayingSink()
        let publisher = NowPlayingInfoPublisher(sink: sink, artwork: ScriptedArtworkLoader(responses: [Self.onePixelPNG]))

        let follow = publisher.publish(NowPlaying(title: "Song", coverURL: URL(string: "https://img.invalid/c.png")))
        publisher.clear()
        await follow?.value

        XCTAssertNil(sink.lastInfo)
    }

    func testArtworkCacheIsBounded() async {
        let limit = NowPlayingInfoPublisher.artworkCacheLimit
        let loader = ScriptedArtworkLoader(responses: Array(repeating: Self.onePixelPNG, count: limit + 2))
        let publisher = NowPlayingInfoPublisher(sink: RecordingNowPlayingSink(), artwork: loader)
        let covers = (0...limit).map { NowPlaying(coverURL: URL(string: "https://img.invalid/\($0).png")) }

        for cover in covers {
            await publisher.publish(cover)?.value
        }
        XCTAssertNil(publisher.publish(covers[limit]))
        await publisher.publish(covers[0])?.value

        let fetched = await loader.fetchedURLs
        XCTAssertEqual(fetched.count, limit + 2)
    }

    func testClearDropsTheCachedArtwork() async {
        let loader = ScriptedArtworkLoader(responses: [Self.onePixelPNG, Self.onePixelPNG])
        let publisher = NowPlayingInfoPublisher(sink: RecordingNowPlayingSink(), artwork: loader)
        let cover = NowPlaying(coverURL: URL(string: "https://img.invalid/cover.png"))
        await publisher.publish(cover)?.value

        publisher.clear()
        await publisher.publish(cover)?.value

        let fetched = await loader.fetchedURLs
        XCTAssertEqual(fetched.count, 2)
    }
}

/// Records what the publisher sends to the system: the current info, nil once cleared.
@MainActor
private final class RecordingNowPlayingSink: NowPlayingInfoSink {
    private(set) var lastInfo: [String: Any]?
    private(set) var clearCount = 0

    func setNowPlayingInfo(_ info: [String: Any]) {
        lastInfo = info
    }

    func clearNowPlayingInfo() {
        clearCount += 1
        lastInfo = nil
    }
}

private actor ScriptedArtworkLoader: NowPlayingArtworkLoader {
    private var responses: [Data?]
    private(set) var fetchedURLs: [URL] = []

    init(responses: [Data?] = []) {
        self.responses = responses
    }

    func loadArtwork(from url: URL) async -> Data? {
        fetchedURLs.append(url)
        return responses.isEmpty ? nil : responses.removeFirst()
    }
}
