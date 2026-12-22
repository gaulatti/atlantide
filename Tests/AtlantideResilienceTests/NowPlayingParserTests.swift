import AVFoundation
import XCTest
@testable import AtlantideResilience

final class NowPlayingParserTests: XCTestCase {
    /// Builds a fixture the way AVFoundation reports it: the identifier is "<keySpace>/<key>" for ID3 and ICY
    /// items, and the common identifier for common-space items (commonKey is derived from identifier, read-only).
    private func item(_ key: String, _ value: String, space: AVMetadataKeySpace = .id3, common: AVMetadataIdentifier? = nil) -> AVMutableMetadataItem {
        let item = AVMutableMetadataItem()
        item.keySpace = space
        item.key = key as NSString
        item.value = value as NSString
        item.identifier = common ?? AVMetadataItem.identifier(forKey: key as NSString, keySpace: space)
        return item
    }

    func testICYSeparatesArtistAndTitleAndKeepsWholeTitleWithoutSeparator() {
        XCTAssertEqual(NowPlayingParser.parse([item("StreamTitle", "Marcella Bella - Io domani", space: .icy)]), NowPlaying(title: "Io domani", artist: "Marcella Bella"))
        XCTAssertEqual(NowPlayingParser.parse([item("StreamTitle", "Palazzo", space: .icy)]), NowPlaying(title: "Palazzo"))
    }

    func testID3FramesAndCommonKeys() {
        let items = [item("TIT2", "Io domani"), item("TPE1", "Marcella Bella"), item("TALB", "Le mie canzoni"), item("WXXX", "https://example.test/cover.jpg"), item("TXXX", "play-42")]
        items[3].extraAttributes = [AVMetadataExtraAttributeKey.info: "cover"]
        items[4].extraAttributes = [AVMetadataExtraAttributeKey.info: "palazzo_playback_id"]
        XCTAssertEqual(NowPlayingParser.parse(items), NowPlaying(title: "Io domani", artist: "Marcella Bella", album: "Le mie canzoni", coverURL: URL(string: "https://example.test/cover.jpg"), playbackId: "play-42"))

        let common = [item("title", "Title", space: .common, common: .commonIdentifierTitle), item("artist", "Artist", space: .common, common: .commonIdentifierArtist), item("album", "Album", space: .common, common: .commonIdentifierAlbumName)]
        XCTAssertEqual(NowPlayingParser.parse(common), NowPlaying(title: "Title", artist: "Artist", album: "Album"))
    }

    func testBlankValuesAreIgnoredAndID3TitleIsNotSplit() {
        let parsed = NowPlayingParser.parse([item("TIT2", "   "), item("TIT2", "A - B"), item("TPE1", "\n")])
        XCTAssertEqual(parsed, NowPlaying(title: "A - B"))
        XCTAssertNil(NowPlayingParser.parse([item("TIT2", " \n ")]))
    }
}
