import Foundation
import MediaPlayer
import XCTest
@testable import AtlantideResilience

@MainActor
final class NowPlayingInfoPublisherTests: XCTestCase {
    private let cover = URL(string: "https://img.example.test/caruso.jpg")!

    func testPublishesTitleArtistAlbumAndLiveStream() {
        let sink = RecordingNowPlayingSink()
        let publisher = NowPlayingInfoPublisher(sink: sink, fetcher: FakeArtworkFetcher(), makeArtwork: artworkMaker)

        publisher.publish(NowPlaying(title: "Caruso", artist: "Lucio Dalla", album: "Dalla"))

        let info = latestInfo(sink)
        XCTAssertEqual(info?[MPMediaItemPropertyTitle] as? String, "Caruso")
        XCTAssertEqual(info?[MPMediaItemPropertyArtist] as? String, "Lucio Dalla")
        XCTAssertEqual(info?[MPMediaItemPropertyAlbumTitle] as? String, "Dalla")
        XCTAssertEqual(info?[MPNowPlayingInfoPropertyIsLiveStream] as? Bool, true)
        XCTAssertNil(info?[MPMediaItemPropertyArtwork])
    }

    func testNilFieldsAreOmittedButLiveStreamIsStillSet() {
        let sink = RecordingNowPlayingSink()
        let publisher = NowPlayingInfoPublisher(sink: sink, fetcher: FakeArtworkFetcher(), makeArtwork: artworkMaker)

        publisher.publish(NowPlaying(title: "Only a title"))

        let info = latestInfo(sink)
        XCTAssertEqual(info?[MPMediaItemPropertyTitle] as? String, "Only a title")
        XCTAssertNil(info?[MPMediaItemPropertyArtist])
        XCTAssertNil(info?[MPMediaItemPropertyAlbumTitle])
        XCTAssertEqual(info?[MPNowPlayingInfoPropertyIsLiveStream] as? Bool, true)
    }

    func testArtworkIsAddedOnceFetchedAndFetchedOncePerURL() async throws {
        let sink = RecordingNowPlayingSink()
        let fetcher = FakeArtworkFetcher()
        let publisher = NowPlayingInfoPublisher(sink: sink, fetcher: fetcher, makeArtwork: artworkMaker)

        publisher.publish(NowPlaying(title: "Caruso", artist: "Lucio Dalla", coverURL: cover))
        try await waitUntil { self.latestInfo(sink)?[MPMediaItemPropertyArtwork] != nil }
        publisher.publish(NowPlaying(title: "Caruso 2", artist: "Lucio Dalla", coverURL: cover))
        try await waitUntil { self.latestInfo(sink)?[MPMediaItemPropertyArtwork] != nil }

        XCTAssertEqual(latestInfo(sink)?[MPMediaItemPropertyTitle] as? String, "Caruso 2")
        XCTAssertEqual(latestInfo(sink)?[MPMediaItemPropertyArtwork] as? String, "artwork:caruso.jpg")
        let requested = await fetcher.requested
        XCTAssertEqual(requested, [cover])
    }

    func testPublishingTheSameSongAgainSendsNothingNew() {
        let sink = RecordingNowPlayingSink()
        let publisher = NowPlayingInfoPublisher(sink: sink, fetcher: FakeArtworkFetcher(), makeArtwork: artworkMaker)
        let song = NowPlaying(title: "Caruso")

        publisher.publish(song)
        publisher.publish(song)

        XCTAssertEqual(sink.values.count, 1)
    }

    func testStaleArtworkIsNotAppliedAfterTheSongChanges() async throws {
        let sink = RecordingNowPlayingSink()
        let fetcher = FakeArtworkFetcher()
        let publisher = NowPlayingInfoPublisher(sink: sink, fetcher: fetcher, makeArtwork: artworkMaker)

        publisher.publish(NowPlaying(title: "Caruso", coverURL: cover))
        publisher.publish(NowPlaying(title: "Next song"))
        try await waitUntil { await fetcher.requested.count == 1 }
        try await Task.sleep(nanoseconds: 20_000_000)

        XCTAssertEqual(latestInfo(sink)?[MPMediaItemPropertyTitle] as? String, "Next song")
        XCTAssertNil(latestInfo(sink)?[MPMediaItemPropertyArtwork])
    }

    func testAFailedDownloadIsRetriedForTheNextSong() async throws {
        let sink = RecordingNowPlayingSink()
        let fetcher = FakeArtworkFetcher(failuresBeforeSuccess: 1)
        let publisher = NowPlayingInfoPublisher(sink: sink, fetcher: fetcher, makeArtwork: artworkMaker)

        publisher.publish(NowPlaying(title: "First", coverURL: cover))
        try await waitUntil { await fetcher.requested.count == 1 }
        try await Task.sleep(nanoseconds: 20_000_000)
        XCTAssertNil(latestInfo(sink)?[MPMediaItemPropertyArtwork])

        publisher.publish(NowPlaying(title: "Second", coverURL: cover))
        try await waitUntil { self.latestInfo(sink)?[MPMediaItemPropertyArtwork] != nil }

        let requested = await fetcher.requested
        XCTAssertEqual(requested.count, 2)
    }

    func testClearSendsNilAndTheNextPublishSendsAgain() {
        let sink = RecordingNowPlayingSink()
        let publisher = NowPlayingInfoPublisher(sink: sink, fetcher: FakeArtworkFetcher(), makeArtwork: artworkMaker)
        let song = NowPlaying(title: "Caruso")

        publisher.publish(song)
        publisher.clear()
        publisher.publish(song)

        XCTAssertEqual(sink.values.count, 3)
        XCTAssertNil(infoAt(1, sink))
        XCTAssertEqual(infoAt(2, sink)?[MPMediaItemPropertyTitle] as? String, "Caruso")
    }

    func testNoArtworkIsAppliedWhenTheMakerReturnsNil() async throws {
        let sink = RecordingNowPlayingSink()
        let fetcher = FakeArtworkFetcher()
        let publisher = NowPlayingInfoPublisher(sink: sink, fetcher: fetcher, makeArtwork: { _ in nil })

        publisher.publish(NowPlaying(title: "Caruso", coverURL: cover))
        try await waitUntil { await fetcher.requested.count == 1 }
        try await Task.sleep(nanoseconds: 20_000_000)

        XCTAssertEqual(sink.values.count, 1)
        XCTAssertNil(latestInfo(sink)?[MPMediaItemPropertyArtwork])
    }

    func testTheOldestCoverIsFetchedAgainOnceTheCacheIsFull() async throws {
        let sink = RecordingNowPlayingSink()
        let fetcher = FakeArtworkFetcher()
        let publisher = NowPlayingInfoPublisher(
            sink: sink, fetcher: fetcher, makeArtwork: artworkMaker, artworkCacheLimit: 1
        )
        let other = URL(string: "https://img.example.test/other.jpg")!

        for (title, url) in [("One", cover), ("Two", other), ("Three", cover)] {
            publisher.publish(NowPlaying(title: title, coverURL: url))
            try await waitUntil { self.latestInfo(sink)?[MPMediaItemPropertyArtwork] != nil }
        }

        let requested = await fetcher.requested
        XCTAssertEqual(requested, [cover, other, cover])
    }

    func testHTTPArtworkFetcherReturnsTheBodyAndRejectsErrorStatuses() async throws {
        let fetcher = HTTPNowPlayingArtworkFetcher(client: FakeArtworkHTTPClient())

        let data = try await fetcher.imageData(for: URL(string: "https://img.example.test/200")!)
        XCTAssertEqual(data, Data("image bytes".utf8))

        do {
            _ = try await fetcher.imageData(for: URL(string: "https://img.example.test/404")!)
            XCTFail("expected a status error")
        } catch let error as URLError {
            XCTAssertEqual(error.code, .badServerResponse)
        }
    }

    func testInfoCenterSinkWritesAndClearsTheGivenCenter() {
        let center = FakeNowPlayingInfoCenter()
        let sink = MPNowPlayingInfoCenterSink(center: center)

        sink.setNowPlayingInfo(NowPlayingInfoPublisher.info(for: NowPlaying(title: "Caruso"), artwork: nil))
        XCTAssertEqual(center.nowPlayingInfo?[MPMediaItemPropertyTitle] as? String, "Caruso")
        XCTAssertEqual(center.nowPlayingInfo?[MPNowPlayingInfoPropertyIsLiveStream] as? Bool, true)

        sink.setNowPlayingInfo(nil)
        XCTAssertNil(center.nowPlayingInfo)
        XCTAssertEqual(center.writes, 2)
    }

    #if !canImport(UIKit)
    func testThereIsNoArtworkWithoutUIKit() {
        XCTAssertNil(defaultNowPlayingArtwork(from: Data()))
    }
    #endif

    // MARK: - Helpers

    private var artworkMaker: (Data) -> Any? {
        { data in "artwork:" + String(decoding: data, as: UTF8.self) }
    }

    /// The most recent info sent to the sink; nil when the last send cleared it.
    private func latestInfo(_ sink: RecordingNowPlayingSink) -> [String: Any]? {
        infoAt(sink.values.count - 1, sink)
    }

    private func infoAt(_ index: Int, _ sink: RecordingNowPlayingSink) -> [String: Any]? {
        sink.values[index] ?? nil
    }

    /// Polls until the condition holds, so the test does not depend on a single fixed delay.
    private func waitUntil(_ condition: () async -> Bool) async throws {
        for _ in 0..<500 {
            if await condition() { return }
            try await Task.sleep(nanoseconds: 2_000_000)
        }
        XCTFail("condition not met in time")
    }
}

@MainActor
private final class RecordingNowPlayingSink: NowPlayingInfoSink {
    private(set) var values: [[String: Any]?] = []

    func setNowPlayingInfo(_ info: [String: Any]?) {
        values.append(info)
    }
}

/// Stands in for MPNowPlayingInfoCenter, so no test writes to the system's now-playing info.
private final class FakeNowPlayingInfoCenter: NowPlayingInfoCenter {
    private(set) var writes = 0
    var nowPlayingInfo: [String: Any]? {
        didSet { writes += 1 }
    }
}

private actor FakeArtworkFetcher: NowPlayingArtworkFetching {
    private(set) var requested: [URL] = []
    private var failuresBeforeSuccess: Int

    init(failuresBeforeSuccess: Int = 0) {
        self.failuresBeforeSuccess = failuresBeforeSuccess
    }

    func imageData(for url: URL) async throws -> Data {
        requested.append(url)
        if failuresBeforeSuccess > 0 {
            failuresBeforeSuccess -= 1
            throw URLError(.timedOut)
        }
        return Data(url.lastPathComponent.utf8)
    }
}

/// Answers in memory; the last path component is the status.
private struct FakeArtworkHTTPClient: NowPlayingHTTPClient {
    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        let response = HTTPURLResponse(
            url: request.url!,
            statusCode: Int(request.url!.lastPathComponent) ?? 500,
            httpVersion: nil,
            headerFields: nil
        )!
        return (Data("image bytes".utf8), response)
    }
}
