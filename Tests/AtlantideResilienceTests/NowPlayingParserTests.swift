import AVFoundation
import Foundation
import XCTest
@testable import AtlantideResilience

final class NowPlayingParserTests: XCTestCase {
    func testICYStreamTitleWithSeparatorSplitsArtistAndTitle() async {
        let result = await NowPlayingParser.parse([
            fixture(identifier: .icyMetadataStreamTitle, value: "Artist Name - Song Title"),
        ])

        XCTAssertEqual(result.artist, "Artist Name")
        XCTAssertEqual(result.title, "Song Title")
        XCTAssertNil(result.album)
        XCTAssertNil(result.coverURL)
    }

    func testICYStreamTitleSplitsOnlyOnTheFirstSeparator() async {
        let result = await NowPlayingParser.parse([
            fixture(identifier: .icyMetadataStreamTitle, value: "A - B - C"),
        ])

        XCTAssertEqual(result.artist, "A")
        XCTAssertEqual(result.title, "B - C")
    }

    func testICYStreamTitleWithoutSeparatorIsTitleOnly() async {
        let result = await NowPlayingParser.parse([
            fixture(identifier: .icyMetadataStreamTitle, value: "Just A Title"),
        ])

        XCTAssertEqual(result.title, "Just A Title")
        XCTAssertNil(result.artist)
    }

    func testCommonTitleIsSplitLikeICY() async {
        let result = await NowPlayingParser.parse([
            fixture(commonKey: .commonKeyTitle, value: "Artist - Title"),
        ])

        XCTAssertEqual(result.artist, "Artist")
        XCTAssertEqual(result.title, "Title")
    }

    func testID3TitleIsNeverSplit() async {
        let result = await NowPlayingParser.parse([
            fixture(identifier: .id3MetadataTitleDescription, value: "Part A - Part B"),
        ])

        XCTAssertEqual(result.title, "Part A - Part B")
        XCTAssertNil(result.artist)
    }

    func testID3LeadPerformerAndAlbumTitleFillTheirFields() async {
        let result = await NowPlayingParser.parse([
            fixture(identifier: .id3MetadataLeadPerformer, value: "The Performer"),
            fixture(identifier: .id3MetadataAlbumTitle, value: "The Album"),
        ])

        XCTAssertEqual(result.artist, "The Performer")
        XCTAssertEqual(result.album, "The Album")
    }

    func testWXXXCoverFrameYieldsCoverURL() async {
        let result = await NowPlayingParser.parse([
            fixture(identifier: .id3MetadataUserURL, description: "cover", value: "https://img.invalid/cover.jpg"),
        ])

        XCTAssertEqual(result.coverURL, URL(string: "https://img.invalid/cover.jpg"))
    }

    func testWXXXCoverDescriptionMatchesWhateverItsCase() async {
        let result = await NowPlayingParser.parse([
            fixture(identifier: .id3MetadataUserURL, description: "Cover", value: "https://img.invalid/c.png"),
        ])

        XCTAssertEqual(result.coverURL, URL(string: "https://img.invalid/c.png"))
    }

    func testWXXXWithAnotherDescriptionOrWithoutOneIsIgnored() async {
        let other = await NowPlayingParser.parse([
            fixture(identifier: .id3MetadataUserURL, description: "homepage", value: "https://example.invalid/"),
        ])
        let unlabelled = await NowPlayingParser.parse([
            fixture(identifier: .id3MetadataUserURL, value: "https://img.invalid/cover.jpg"),
        ])

        XCTAssertNil(other.coverURL)
        XCTAssertNil(unlabelled.coverURL)
    }

    func testCoverMustBeAnHTTPOrHTTPSURL() async {
        let result = await NowPlayingParser.parse([
            fixture(identifier: .id3MetadataUserURL, description: "cover", value: "file:///private/cover.jpg"),
            fixture(commonKey: .commonKeyArtwork, value: "not a url"),
        ])

        XCTAssertNil(result.coverURL)
    }

    func testTXXXPalazzoPlaybackIdentifierIsRead() async {
        let result = await NowPlayingParser.parse([
            fixture(identifier: .id3MetadataUserText, description: "palazzo_playback_id", value: "pb-7f3a"),
        ])

        XCTAssertEqual(result.playbackId, "pb-7f3a")
    }

    func testOtherTXXXDescriptionsAreIgnored() async {
        let result = await NowPlayingParser.parse([
            fixture(identifier: .id3MetadataUserText, description: "replaygain_track_gain", value: "-6.2 dB"),
        ])

        XCTAssertNil(result.playbackId)
    }

    func testCommonKeysFillArtistAlbumAndArtwork() async {
        let result = await NowPlayingParser.parse([
            fixture(commonKey: .commonKeyArtist, value: "Common Artist"),
            fixture(commonKey: .commonKeyAlbumName, value: "Common Album"),
            fixture(commonKey: .commonKeyArtwork, value: "https://img.invalid/art.png"),
        ])

        XCTAssertEqual(result.artist, "Common Artist")
        XCTAssertEqual(result.album, "Common Album")
        XCTAssertEqual(result.coverURL, URL(string: "https://img.invalid/art.png"))
    }

    func testBlankValuesBecomeNil() async {
        let result = await NowPlayingParser.parse([
            fixture(identifier: .id3MetadataLeadPerformer, value: "   "),
            fixture(identifier: .id3MetadataAlbumTitle, value: ""),
            fixture(identifier: .id3MetadataTitleDescription, value: " \n\t "),
            fixture(identifier: .id3MetadataUserText, description: "palazzo_playback_id", value: "  "),
        ])

        XCTAssertEqual(result, NowPlaying())
    }

    func testBlankICYStreamTitleLeavesEveryFieldNil() async {
        let result = await NowPlayingParser.parse([
            fixture(identifier: .icyMetadataStreamTitle, value: "   "),
        ])

        XCTAssertEqual(result, NowPlaying())
    }

    func testFirstNonBlankValueInItemOrderWins() async {
        let result = await NowPlayingParser.parse([
            fixture(identifier: .id3MetadataLeadPerformer, value: " "),
            fixture(identifier: .id3MetadataLeadPerformer, value: "First"),
            fixture(identifier: .id3MetadataLeadPerformer, value: "Second"),
            fixture(identifier: .icyMetadataStreamTitle, value: "ICY Artist - ICY Title"),
        ])

        XCTAssertEqual(result.artist, "First")
        XCTAssertEqual(result.title, "ICY Title")
    }

    func testICYAndID3CanBothFillFields() async {
        let result = await NowPlayingParser.parse([
            fixture(identifier: .icyMetadataStreamTitle, value: "Stream Artist - Stream Title"),
            fixture(identifier: .id3MetadataAlbumTitle, value: "Stream Album"),
            fixture(identifier: .id3MetadataUserText, description: "palazzo_playback_id", value: "pb-1"),
        ])

        XCTAssertEqual(result.artist, "Stream Artist")
        XCTAssertEqual(result.title, "Stream Title")
        XCTAssertEqual(result.album, "Stream Album")
        XCTAssertEqual(result.playbackId, "pb-1")
    }

    func testOverlayingKeepsFieldsThatTheNewerGroupDoesNotCarry() {
        let known = NowPlaying(
            title: "Old Title",
            artist: "Old Artist",
            album: "Old Album",
            coverURL: URL(string: "https://img.invalid/old.jpg"),
            playbackId: "pb-old"
        )
        let group = NowPlaying(title: "Old Title")

        let merged = known.overlaying(group)

        XCTAssertEqual(merged.title, "Old Title")
        XCTAssertEqual(merged.artist, "Old Artist")
        XCTAssertEqual(merged.album, "Old Album")
        XCTAssertEqual(merged.coverURL, URL(string: "https://img.invalid/old.jpg"))
        XCTAssertEqual(merged.playbackId, "pb-old")
    }

    func testOverlayingANewSongKeepsNothingOfThePreviousOne() {
        let known = NowPlaying(
            title: "Old Title",
            artist: "Old Artist",
            album: "Old Album",
            coverURL: URL(string: "https://img.invalid/old.jpg"),
            playbackId: "pb-old"
        )

        for newer in [
            NowPlaying(title: "New Title"),
            NowPlaying(artist: "New Artist"),
            NowPlaying(playbackId: "pb-new"),
        ] {
            XCTAssertEqual(known.overlaying(newer), newer)
        }
    }

    /// An item as AVFoundation reports it: ID3 user frames carry their description in the info attribute.
    private func fixture(
        identifier: AVMetadataIdentifier? = nil,
        commonKey: AVMetadataKey? = nil,
        description: String? = nil,
        value: String
    ) -> AVMutableMetadataItem {
        let item = AVMutableMetadataItem()
        if let commonKey {
            // commonKey is read-only; in the common key space the key is the common key's name.
            item.keySpace = .common
            item.key = commonKey.rawValue as NSString
        }
        if let identifier {
            item.identifier = identifier
        }
        if let description {
            item.extraAttributes = [.info: description]
        }
        item.value = value as NSString
        return item
    }
}
