import AVFoundation
import Foundation
import XCTest
@testable import AtlantideResilience

@MainActor
final class NowPlayingSessionTests: XCTestCase {
    func testTheHeldSessionStaysTheOutputDelegate() {
        let session = NowPlayingSession(client: NowPlayingClient(transport: NoRequestTransport()), onTitle: { _ in }, onNowPlaying: { _ in })

        XCTAssertTrue(session.output.delegate === session)
    }

    func testGroupsAreAppliedInArrivalOrderAndANewSongDropsStaleFields() async {
        var titles: [String?] = []
        var values: [NowPlaying] = []
        let session = NowPlayingSession(client: NowPlayingClient(transport: NoRequestTransport()), onTitle: { titles.append($0) }, onNowPlaying: { values.append($0) })

        session.receive([streamTitle("A - One"), item(.id3MetadataAlbumTitle, "First Album")])
        session.receive([streamTitle("Two")])
        await session.drain()

        XCTAssertEqual(titles, ["A - One", "Two"])
        XCTAssertEqual(values, [
            NowPlaying(title: "One", artist: "A", album: "First Album"),
            NowPlaying(title: "Two"),
        ])
    }

    func testResultsReceivedBeforeInvalidationNeverApplyAfterIt() async {
        var calls = 0
        let session = NowPlayingSession(client: NowPlayingClient(transport: NoRequestTransport()), onTitle: { _ in calls += 1 }, onNowPlaying: { _ in calls += 1 })

        session.receive([streamTitle("A - One")])
        session.invalidate()
        for _ in 0..<100 { await Task.yield() }

        XCTAssertEqual(calls, 0)
    }

    func testDelegateCallbackAppliesTheItemsOfEveryGroup() async {
        var values: [NowPlaying] = []
        let session = NowPlayingSession(client: NowPlayingClient(transport: NoRequestTransport()), onTitle: { _ in }, onNowPlaying: { values.append($0) })
        let range = CMTimeRange(start: .zero, duration: CMTime(value: 1, timescale: 1))

        session.metadataOutput(
            session.output,
            didOutputTimedMetadataGroups: [
                AVTimedMetadataGroup(items: [streamTitle("A - One")], timeRange: range),
                AVTimedMetadataGroup(items: [item(.id3MetadataAlbumTitle, "Album")], timeRange: range),
            ],
            from: nil
        )
        await session.drain()

        XCTAssertEqual(values, [NowPlaying(title: "One", artist: "A", album: "Album")])
    }

    private func streamTitle(_ value: String) -> AVMetadataItem {
        item(.icyMetadataStreamTitle, value)
    }

    private func item(_ identifier: AVMetadataIdentifier, _ value: String) -> AVMetadataItem {
        let item = AVMutableMetadataItem()
        item.identifier = identifier
        item.value = value as NSString
        return item
    }
}

private struct NoRequestTransport: NowPlayingHTTPClient {
    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        XCTFail("Unexpected now-playing request")
        throw URLError(.badServerResponse)
    }
}
