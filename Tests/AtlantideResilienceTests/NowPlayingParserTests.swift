import AVFoundation
import XCTest
@testable import AtlantideResilience

final class NowPlayingParserTests: XCTestCase {
    func testICYWithSeparatorSplitsArtistAndTitleAndKeepsStreamTitle() async {
        let result = await NowPlayingParser.parse([
            metadataItem(identifier: "icy/StreamTitle", value: "Lucio Dalla - Caruso"),
        ])

        XCTAssertEqual(result.nowPlaying.artist, "Lucio Dalla")
        XCTAssertEqual(result.nowPlaying.title, "Caruso")
        XCTAssertNil(result.nowPlaying.album)
        XCTAssertEqual(result.streamTitle, "Lucio Dalla - Caruso")
    }

    func testICYWithoutSeparatorIsTitleOnly() async {
        let result = await NowPlayingParser.parse([
            metadataItem(identifier: "icy/StreamTitle", value: "Station jingle"),
        ])

        XCTAssertNil(result.nowPlaying.artist)
        XCTAssertEqual(result.nowPlaying.title, "Station jingle")
        XCTAssertEqual(result.streamTitle, "Station jingle")
    }

    func testICYSplitsOnlyOnTheFirstSeparator() async {
        let result = await NowPlayingParser.parse([
            metadataItem(identifier: "icy/StreamTitle", value: "Artist - Song - Live"),
        ])

        XCTAssertEqual(result.nowPlaying.artist, "Artist")
        XCTAssertEqual(result.nowPlaying.title, "Song - Live")
    }

    func testICYIsRecognisedByKeySpaceAndKeyWhenNoIdentifier() async {
        let result = await NowPlayingParser.parse([
            metadataItem(keySpace: "icy", key: "StreamTitle", value: "Artist - Song"),
        ])

        XCTAssertEqual(result.nowPlaying.artist, "Artist")
        XCTAssertEqual(result.nowPlaying.title, "Song")
    }

    func testID3FramesWinOverICYForTitleArtistAndAlbum() async {
        let result = await NowPlayingParser.parse([
            metadataItem(identifier: "icy/StreamTitle", value: "Icy Artist - Icy Title"),
            metadataItem(identifier: "id3/TIT2", value: "ID Title"),
            metadataItem(identifier: "id3/TPE1", value: "ID Artist"),
            metadataItem(identifier: "id3/TALB", value: "ID Album"),
        ])

        XCTAssertEqual(result.nowPlaying.title, "ID Title")
        XCTAssertEqual(result.nowPlaying.artist, "ID Artist")
        XCTAssertEqual(result.nowPlaying.album, "ID Album")
        XCTAssertEqual(result.streamTitle, "Icy Artist - Icy Title")
    }

    func testWXXXCoverAndTXXXPlaybackIdAreRead() async {
        let result = await NowPlayingParser.parse([
            metadataItem(identifier: "id3/WXXX", info: "cover", value: "https://img.example.test/cover.jpg"),
            metadataItem(identifier: "id3/TXXX", info: "palazzo_playback_id", value: "pb-123"),
        ])

        XCTAssertEqual(result.nowPlaying.coverURL, URL(string: "https://img.example.test/cover.jpg"))
        XCTAssertEqual(result.nowPlaying.playbackId, "pb-123")
    }

    func testWXXXWithANonWebURLIsIgnored() async {
        let result = await NowPlayingParser.parse([
            metadataItem(identifier: "id3/WXXX", info: "cover", value: "file:///private/cover.jpg"),
        ])

        XCTAssertNil(result.nowPlaying.coverURL)
    }

    func testTXXXWithAnotherDescriptionIsIgnored() async {
        let result = await NowPlayingParser.parse([
            metadataItem(identifier: "id3/TXXX", info: "other_key", value: "pb-999"),
        ])

        XCTAssertNil(result.nowPlaying.playbackId)
    }

    func testCommonKeysFillFieldsWhenThereAreNoID3Frames() async {
        let result = await NowPlayingParser.parse([
            metadataItem(commonKey: .commonKeyTitle, value: "Common Title"),
            metadataItem(commonKey: .commonKeyArtist, value: "Common Artist"),
            metadataItem(commonKey: .commonKeyAlbumName, value: "Common Album"),
        ])

        XCTAssertEqual(result.nowPlaying.title, "Common Title")
        XCTAssertEqual(result.nowPlaying.artist, "Common Artist")
        XCTAssertEqual(result.nowPlaying.album, "Common Album")
        XCTAssertEqual(result.streamTitle, "Common Title")
    }

    func testICYFillsOnlyTheGapsLeftByID3() async {
        let result = await NowPlayingParser.parse([
            metadataItem(identifier: "icy/StreamTitle", value: "Icy Artist - Icy Title"),
            metadataItem(identifier: "id3/TIT2", value: "ID Title"),
        ])

        XCTAssertEqual(result.nowPlaying.title, "ID Title")
        XCTAssertEqual(result.nowPlaying.artist, "Icy Artist")
    }

    func testBlankValuesBecomeNil() async {
        let result = await NowPlayingParser.parse([
            metadataItem(identifier: "icy/StreamTitle", value: "   "),
            metadataItem(identifier: "id3/TPE1", value: ""),
            metadataItem(identifier: "id3/TALB", value: "  \n "),
            metadataItem(identifier: "id3/TXXX", info: "palazzo_playback_id", value: " "),
        ])

        XCTAssertEqual(result, NowPlayingParseResult(streamTitle: nil, nowPlaying: NowPlaying()))
    }

    func testICYWithBlankArtistSideLeavesArtistNil() async {
        let result = await NowPlayingParser.parse([
            metadataItem(identifier: "icy/StreamTitle", value: " - Song"),
        ])

        XCTAssertNil(result.nowPlaying.artist)
        XCTAssertEqual(result.nowPlaying.title, "Song")
    }

    func testEmptyBatchParsesToNothing() async {
        let result = await NowPlayingParser.parse([])

        XCTAssertEqual(result, NowPlayingParseResult(streamTitle: nil, nowPlaying: NowPlaying()))
    }

    func testABatchWithOnlyUnrelatedFramesHasNoSongMetadata() async {
        let unrelated = await NowPlayingParser.parse([
            metadataItem(identifier: "id3/PRIV", value: "timestamp"),
        ])
        let song = await NowPlayingParser.parse([
            metadataItem(identifier: "id3/TPE1", value: "Lucio Dalla"),
        ])

        XCTAssertFalse(unrelated.hasSongMetadata)
        XCTAssertTrue(song.hasSongMetadata)
    }

    // MARK: - Fixtures

    /// An in-memory timed metadata item, the same kind AVPlayer delivers for ICY and ID3 frames.
    private func metadataItem(
        identifier: String? = nil,
        keySpace: String? = nil,
        key: String? = nil,
        commonKey: AVMetadataKey? = nil,
        info: String? = nil,
        value: String
    ) -> AVMetadataItem {
        let item = AVMutableMetadataItem()
        if let identifier {
            item.identifier = AVMetadataIdentifier(rawValue: identifier)
        }
        if let keySpace {
            item.keySpace = AVMetadataKeySpace(rawValue: keySpace)
        }
        if let key {
            item.key = key as NSString
        }
        // `commonKey` is read-only; an item in the common key space reports its key as the common key.
        if let commonKey {
            item.keySpace = .common
            item.key = commonKey.rawValue as NSString
        }
        if let info {
            item.extraAttributes = [.info: info]
        }
        item.value = value as NSString
        return item
    }
}
