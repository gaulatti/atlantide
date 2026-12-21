import AVFoundation
import XCTest
@testable import AtlantideResilience

final class NowPlayingParserTests: XCTestCase {
    func testMetadataDelegateDeliversRawFirstTitleAndStructuredMetadata() async {
        let received = expectation(description: "metadata delivered")
        let collector = MetadataCollector { items, title, hasTitle in
            var streamTitle: String? = "Previous"
            var nowPlaying: NowPlaying?
            NowPlayingParser.apply(items, rawTitle: title, hasTitle: hasTitle,
                                   streamTitle: &streamTitle, nowPlaying: &nowPlaying)
            XCTAssertTrue(hasTitle)
            XCTAssertEqual(streamTitle, " Artist - Song ")
            XCTAssertEqual(nowPlaying?.title, "Song")
            XCTAssertEqual(nowPlaying?.artist, "Artist")
            received.fulfill()
        }
        let groups = [AVTimedMetadataGroup(items: [
            common("title", value: " Artist - Song "),
            common("title", value: "Other - Track"),
        ], timeRange: .zero)]
        collector.metadataOutput(AVPlayerItemMetadataOutput(identifiers: nil), didOutputTimedMetadataGroups: groups, from: nil)
        await fulfillment(of: [received], timeout: 2)
    }

    func testMetadataDelegateKeepsExistingTitleWhenGroupHasNoMatchingTitle() async {
        let received = expectation(description: "metadata without title delivered")
        let collector = MetadataCollector { items, title, hasTitle in
            var streamTitle: String? = "Previous raw title"
            var nowPlaying: NowPlaying?
            NowPlayingParser.apply(items, rawTitle: title, hasTitle: hasTitle,
                                   streamTitle: &streamTitle, nowPlaying: &nowPlaying)
            XCTAssertEqual(streamTitle, "Previous raw title")
            XCTAssertEqual(nowPlaying?.artist, "New artist")
            received.fulfill()
        }
        let group = AVTimedMetadataGroup(items: [item("id3/TPE1", value: "New artist")], timeRange: .zero)
        collector.metadataOutput(AVPlayerItemMetadataOutput(identifiers: nil), didOutputTimedMetadataGroups: [group], from: nil)
        await fulfillment(of: [received], timeout: 2)
    }

    func testApplyWritesRawTitleAndNowPlayingWhenGroupHasTitle() {
        var streamTitle: String? = "Previous"
        var nowPlaying: NowPlaying?
        NowPlayingParser.apply([item("icy/StreamTitle", value: "Artist - Song")], rawTitle: "Artist - Song", hasTitle: true,
                               streamTitle: &streamTitle, nowPlaying: &nowPlaying)
        XCTAssertEqual(streamTitle, "Artist - Song")
        XCTAssertEqual(nowPlaying, NowPlaying(title: "Song", artist: "Artist", album: nil, coverURL: nil, playbackId: nil))
    }

    func testApplyKeepsStreamTitleWhenGroupHasNoTitleItem() {
        var streamTitle: String? = "Station"
        var nowPlaying: NowPlaying?
        NowPlayingParser.apply([item("id3/TALB", value: "Album only")], rawTitle: nil, hasTitle: false,
                               streamTitle: &streamTitle, nowPlaying: &nowPlaying)
        XCTAssertEqual(streamTitle, "Station")
        XCTAssertEqual(nowPlaying, NowPlaying(title: nil, artist: nil, album: "Album only", coverURL: nil, playbackId: nil))
    }

    func testApplyClearsStreamTitleWhenTitleItemLoadsNothing() {
        var streamTitle: String? = "Previous"
        var nowPlaying: NowPlaying?
        NowPlayingParser.apply([item("id3/TIT2", value: "  ")], rawTitle: nil, hasTitle: true,
                               streamTitle: &streamTitle, nowPlaying: &nowPlaying)
        XCTAssertNil(streamTitle)
        XCTAssertEqual(nowPlaying, NowPlaying(title: nil, artist: nil, album: nil, coverURL: nil, playbackId: nil))
    }

    func testICYTitleSplitsOnlyAtFirstSeparator() {
        XCTAssertEqual(NowPlayingParser.parse([item("icy/StreamTitle", value: "Artist - Song - Live")]),
                       NowPlaying(title: "Song - Live", artist: "Artist", album: nil, coverURL: nil, playbackId: nil))
        XCTAssertEqual(NowPlayingParser.parse([item("icy/StreamTitle", value: "Station")]),
                       NowPlaying(title: "Station", artist: nil, album: nil, coverURL: nil, playbackId: nil))
    }

    func testID3FramesPopulateFieldsWithoutSplittingTIT2() {
        let metadata = [
            item("id3/TIT2", value: "Song - Subtitle"),
            item("id3/TPE1", value: "Artist"),
            item("id3/TALB", value: "Album"),
            item("id3/WXXX", key: "cover", value: "https://example.test/cover.jpg"),
            item("id3/TXXX", key: "palazzo_playback_id", value: "playback-7"),
        ]

        XCTAssertEqual(NowPlayingParser.parse(metadata), NowPlaying(
            title: "Song - Subtitle", artist: "Artist", album: "Album",
            coverURL: URL(string: "https://example.test/cover.jpg"), playbackId: "playback-7"
        ))
    }

    func testCommonKeysAndBlankValues() {
        let metadata = [
            common("title", value: "  \n"),
            common("title", value: "Artist - Common title"),
            common("artist", value: "  "),
            common("artist", value: "Explicit artist"),
            common("albumName", value: "Common album"),
            common("artwork", value: "https://example.test/common.jpg"),
        ]

        XCTAssertEqual(NowPlayingParser.parse(metadata), NowPlaying(
            title: "Common title", artist: "Artist", album: "Common album",
            coverURL: URL(string: "https://example.test/common.jpg"), playbackId: nil
        ))
    }

    func testMissingOrBlankMetadataProducesNoFields() {
        XCTAssertEqual(NowPlayingParser.parse([
            item("icy/StreamTitle", value: "  "),
            item("id3/TIT2", value: "\n\t"),
            item("id3/WXXX", key: "cover", value: "not a URL with spaces"),
            item("id3/TXXX", key: "palazzo_playback_id", value: " "),
        ]), NowPlaying(title: nil, artist: nil, album: nil, coverURL: nil, playbackId: nil))
    }

    private func item(_ identifier: String, key: String? = nil, value: String) -> AVMetadataItem {
        let item = AVMutableMetadataItem()
        item.identifier = AVMetadataIdentifier(rawValue: identifier)
        if let key { item.extraAttributes = [.info: key] }
        item.value = value as NSString
        return item
    }

    private func common(_ key: String, value: String) -> AVMetadataItem {
        let item = AVMutableMetadataItem()
        item.key = key as NSString
        item.keySpace = .common
        item.value = value as NSString
        return item
    }
}
