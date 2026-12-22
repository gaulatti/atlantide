import Foundation
import MediaPlayer
import XCTest
@testable import AtlantideResilience

private final class MockInfoSink: NowPlayingInfoSink, @unchecked Sendable {
    var information: [[String: Any]] = []
    var clears = 0
    func set(_ information: [String: Any]) { self.information.append(information) }
    func clear() { clears += 1 }
}
private struct MockArtworkLoader: NowPlayingArtworkLoader {
    let counter: ArtworkCounter
    func load(_ url: URL) async throws -> Data { counter.count += 1; return Data([1, 2, 3]) }
}
private final class ArtworkCounter: @unchecked Sendable { var count = 0 }

@MainActor
final class NowPlayingInfoPublisherTests: XCTestCase {
    func testPublishesMetadataAndCachesArtworkByURLThenClears() async {
        let sink = MockInfoSink()
        let counter = ArtworkCounter()
        let publisher = NowPlayingInfoPublisher(sink: sink, artworkLoader: MockArtworkLoader(counter: counter))
        let cover = URL(string: "https://example.test/cover.jpg")!
        let value = NowPlaying(title: "Title", artist: "Artist", album: "Album", coverURL: cover)
        await publisher.publish(value)
        await publisher.publish(value)
        XCTAssertEqual(sink.information[0][MPMediaItemPropertyTitle] as? String, "Title")
        XCTAssertEqual(sink.information[0][MPMediaItemPropertyArtist] as? String, "Artist")
        XCTAssertEqual(sink.information[0][MPMediaItemPropertyAlbumTitle] as? String, "Album")
        XCTAssertEqual(sink.information[0][MPNowPlayingInfoPropertyIsLiveStream] as? Bool, true)
        XCTAssertEqual(counter.count, 1)
        publisher.clear()
        XCTAssertEqual(sink.clears, 1)
    }
}
