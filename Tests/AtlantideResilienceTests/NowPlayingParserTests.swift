import AVFoundation
import XCTest
@testable import AtlantideResilience

/// Parser tests over `AVMutableMetadataItem` fixtures (gaulatti/atlantide#45).
final class NowPlayingParserTests: XCTestCase {
    private func item(
        identifier: String? = nil,
        commonKey: String? = nil,
        description: String? = nil,
        value: String?
    ) -> AVMutableMetadataItem {
        let item = AVMutableMetadataItem()
        // `commonKey` is get-only: a `common/<key>` identifier is how a fixture carries one.
        let resolved = identifier ?? commonKey.map { "common/\($0)" }
        item.identifier = resolved.map { AVMetadataIdentifier(rawValue: $0) }
        if let description {
            item.extraAttributes = [.info: description]
        }
        item.value = value.map { $0 as NSString }
        return item
    }

    private func parsed(_ items: [AVMutableMetadataItem]) async -> NowPlaying? {
        let entries = NowPlayingParser.entries(from: items)
        return NowPlayingParser.parse(entries)
    }

    // MARK: ICY

    func testICYWithSeparatorSplitsArtistAndTitle() async {
        let song = await parsed([item(identifier: "icy/StreamTitle", value: "Marcella Bella - Io domani")])
        XCTAssertEqual(song, NowPlaying(title: "Io domani", artist: "Marcella Bella"))
    }

    func testICYSplitsOnlyOnTheFirstSeparator() async {
        let song = await parsed([item(identifier: "icy/StreamTitle", value: "A - B - C")])
        XCTAssertEqual(song, NowPlaying(title: "B - C", artist: "A"))
    }

    func testICYWithoutSeparatorIsTitleOnly() async {
        let song = await parsed([item(identifier: "icy/StreamTitle", value: "Radio Palazzo")])
        XCTAssertEqual(song, NowPlaying(title: "Radio Palazzo"))
        XCTAssertNil(song?.artist)
    }

    func testProgressiveTitleCommonKeyIsSplitLikeICY() async {
        let song = await parsed([item(commonKey: "title", value: "Artist - Song")])
        XCTAssertEqual(song, NowPlaying(title: "Song", artist: "Artist"))
    }

    // MARK: ID3

    func testID3TitleArtistAndAlbumFrames() async {
        let song = await parsed([
            item(identifier: "id3/TIT2", value: "Io domani"),
            item(identifier: "id3/TPE1", value: "Marcella Bella"),
            item(identifier: "id3/TALB", value: "Le mie più belle canzoni"),
        ])
        XCTAssertEqual(
            song,
            NowPlaying(title: "Io domani", artist: "Marcella Bella", album: "Le mie più belle canzoni")
        )
    }

    func testTIT2IsTheTitleAndIsNotSplit() async {
        // An ID3 title with " - " in it stays whole; only ICY and progressive titles split.
        let song = await parsed([item(identifier: "id3/TIT2", value: "Part 1 - Intro")])
        XCTAssertEqual(song, NowPlaying(title: "Part 1 - Intro"))
    }

    func testWXXXCoverDescriptionGivesTheCoverURL() async {
        let song = await parsed([
            item(identifier: "id3/WXXX", description: "cover", value: "https://palazzo.gaulatti.com/cover/42.jpg"),
        ])
        XCTAssertEqual(song?.coverURL, URL(string: "https://palazzo.gaulatti.com/cover/42.jpg"))
        XCTAssertNil(song?.title)
    }

    func testWXXXWithAnotherDescriptionIsIgnored() async {
        let song = await parsed([
            item(identifier: "id3/WXXX", description: "homepage", value: "https://palazzo.gaulatti.com"),
        ])
        XCTAssertNil(song)
    }

    func testTXXXPlaybackIdDescriptionGivesThePlaybackId() async {
        let song = await parsed([
            item(identifier: "id3/TXXX", description: "palazzo_playback_id", value: "song-playback-42"),
        ])
        XCTAssertEqual(song, NowPlaying(playbackId: "song-playback-42"))
    }

    func testTXXXWithAnotherDescriptionIsIgnored() async {
        let song = await parsed([item(identifier: "id3/TXXX", description: "replaygain", value: "-6.2 dB")])
        XCTAssertNil(song)
    }

    // MARK: Common keys

    func testCommonKeysArtistAlbumAndArtwork() async {
        let song = await parsed([
            item(commonKey: "artist", value: "Marcella Bella"),
            item(commonKey: "albumName", value: "Le mie più belle canzoni"),
            item(commonKey: "artwork", value: "https://palazzo.gaulatti.com/cover/42.jpg"),
        ])
        XCTAssertEqual(
            song,
            NowPlaying(
                artist: "Marcella Bella",
                album: "Le mie più belle canzoni",
                coverURL: URL(string: "https://palazzo.gaulatti.com/cover/42.jpg")
            )
        )
    }

    func testFirstValueForAFieldWins() async {
        let song = await parsed([
            item(identifier: "id3/TPE1", value: "First"),
            item(commonKey: "artist", value: "Second"),
        ])
        XCTAssertEqual(song?.artist, "First")
    }

    func testAnItemWithNoKnownFieldContributesNothing() async {
        let song = await parsed([
            item(identifier: "id3/TCON", value: "Pop"),
            item(commonKey: "creator", value: "Someone"),
        ])
        XCTAssertNil(song)
    }

    func testAnItemWithNeitherIdentifierNorCommonKeyContributesNothing() async {
        // Regression (CI run 49762938140): an unkeyed item carrying text is not read as a song field.
        let bare = item(value: "Marcella Bella - Io domani")
        XCTAssertNil(NowPlayingParser.contribution(of: NowPlayingParser.entries(from: [bare])[0]))
        let song = await parsed([bare, item(identifier: "id3/TIT2", value: "Io domani")])
        XCTAssertEqual(song, NowPlaying(title: "Io domani"))
    }

    // MARK: Blank and missing values

    func testBlankValuesGiveNoSong() async {
        let song = await parsed([
            item(identifier: "icy/StreamTitle", value: "   "),
            item(identifier: "id3/TIT2", value: ""),
            item(identifier: "id3/TPE1", value: "\n"),
            item(identifier: "id3/TALB", value: "  "),
        ])
        XCTAssertNil(song)
    }

    func testBlankCoverAndPlaybackIdAreAbsentWhileOtherFieldsStay() async {
        let song = await parsed([
            item(identifier: "id3/TIT2", value: "Io domani"),
            item(identifier: "id3/WXXX", description: "cover", value: " "),
            item(identifier: "id3/TXXX", description: "palazzo_playback_id", value: ""),
        ])
        XCTAssertEqual(song, NowPlaying(title: "Io domani"))
    }

    func testAnItemWithoutAValueIsIgnored() async {
        let song = await parsed([item(identifier: "id3/TPE1", value: nil)])
        XCTAssertNil(song)
    }

    func testICYWithPaddingKeepsTheTitle() async {
        // Trimming leaves no separator, so the whole text is the title.
        let song = await parsed([item(identifier: "icy/StreamTitle", value: "  Io domani  ")])
        XCTAssertEqual(song, NowPlaying(title: "Io domani"))
    }

    func testUserDefinedFrameDescriptionIsReadFromTheInfoExtraAttribute() async {
        // Regression (CI run 49758608151): the SDK names the key `AVMetadataExtraAttributeKey.info`.
        let frame = AVMutableMetadataItem()
        frame.identifier = AVMetadataIdentifier(rawValue: "id3/TXXX")
        frame.extraAttributes = [AVMetadataExtraAttributeKey.info: "palazzo_playback_id"]
        frame.value = "song-playback-7" as NSString
        XCTAssertEqual(NowPlayingParser.entries(from: [frame]).first?.key, "palazzo_playback_id")
        let song = await parsed([frame])
        XCTAssertEqual(song, NowPlaying(playbackId: "song-playback-7"))
    }

    func testCommonIdentifierCarriesTheCommonKeyAVFoundationDerives() async {
        let entries = NowPlayingParser.entries(from: [item(identifier: "common/title", value: "Song")])
        XCTAssertEqual(entries.first?.commonKey, "title")
        XCTAssertEqual(NowPlayingParser.parse(entries), NowPlaying(title: "Song"))
    }

    func testEntriesReadTheIdentifierCommonKeyKeyAndValue() async {
        let entries = NowPlayingParser.entries(from: [
            item(identifier: "id3/WXXX", description: "cover", value: "https://x.test/a.jpg"),
            item(commonKey: "artwork", value: nil),
            item(value: nil),
        ])
        XCTAssertEqual(
            entries,
            [
                TimedMetadataEntry(
                    identifier: "id3/WXXX",
                    commonKey: nil,
                    key: "cover",
                    value: "https://x.test/a.jpg"
                ),
                TimedMetadataEntry(identifier: "common/artwork", commonKey: "artwork", key: nil, value: nil),
                TimedMetadataEntry(identifier: nil, commonKey: nil, key: nil, value: nil),
            ]
        )
    }
}
