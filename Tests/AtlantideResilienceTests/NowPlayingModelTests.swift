import XCTest
@testable import AtlantideResilience

/// The now-playing model: ICY text, the filling rule, and the merge rule (gaulatti/atlantide#45).
final class NowPlayingModelTests: XCTestCase {
    func testCleanedTrimsAndTreatsBlankAsAbsent() {
        XCTAssertEqual(NowPlaying.cleaned("  Io domani \n"), "Io domani")
        XCTAssertNil(NowPlaying.cleaned("   "))
        XCTAssertNil(NowPlaying.cleaned(""))
        XCTAssertNil(NowPlaying.cleaned(nil))
    }

    func testParseICYHandlesNilBlankSeparatorAndNoSeparator() {
        XCTAssertNil(NowPlaying.parseICY(nil))
        XCTAssertNil(NowPlaying.parseICY(" "))
        XCTAssertEqual(
            NowPlaying.parseICY("Marcella Bella - Io domani"),
            NowPlaying(title: "Io domani", artist: "Marcella Bella")
        )
        XCTAssertEqual(NowPlaying.parseICY("Spot"), NowPlaying(title: "Spot"))
    }

    func testDisplayTitleJoinsArtistAndTitle() {
        XCTAssertEqual(NowPlaying(title: "Io domani", artist: "Marcella Bella").displayTitle, "Marcella Bella - Io domani")
        XCTAssertEqual(NowPlaying(title: "Io domani").displayTitle, "Io domani")
        XCTAssertNil(NowPlaying(artist: "Marcella Bella").displayTitle)
        XCTAssertNil(NowPlaying().displayTitle)
    }

    func testIsEmptyOnlyWhenEveryFieldIsAbsent() {
        XCTAssertTrue(NowPlaying().isEmpty)
        XCTAssertFalse(NowPlaying(title: "A").isEmpty)
        XCTAssertFalse(NowPlaying(artist: "A").isEmpty)
        XCTAssertFalse(NowPlaying(album: "A").isEmpty)
        XCTAssertFalse(NowPlaying(coverURL: URL(string: "https://x.test/c.jpg")).isEmpty)
        XCTAssertFalse(NowPlaying(playbackId: "p").isEmpty)
    }

    func testFilledKeepsThisValuesAndFillsTheGaps() {
        let base = NowPlaying(title: "Stream title", album: nil)
        let other = NowPlaying(title: "Other title", artist: "Artist", album: "Album")
        XCTAssertEqual(
            base.filled(by: other),
            NowPlaying(title: "Stream title", artist: "Artist", album: "Album")
        )
    }

    func testMergeGivesStreamTitleAndArtistFirst() {
        let stream = NowPlaying(title: "Stream title", artist: "Stream artist")
        let document = NowPlaying(title: "Doc title", artist: "Doc artist")
        XCTAssertEqual(
            NowPlaying.merge(stream: stream, document: document),
            NowPlaying(title: "Stream title", artist: "Stream artist")
        )
    }

    func testMergeGivesDocumentCoverAndAlbumFirst() {
        let stream = NowPlaying(album: "Stream album", coverURL: URL(string: "https://x.test/stream.jpg"))
        let document = NowPlaying(album: "Doc album", coverURL: URL(string: "https://x.test/doc.jpg"))
        XCTAssertEqual(
            NowPlaying.merge(stream: stream, document: document),
            NowPlaying(
                album: "Doc album",
                coverURL: URL(string: "https://x.test/doc.jpg")
            )
        )
    }

    func testMergeFallsBackToWhicheverSourceIsPresent() {
        let stream = NowPlaying(title: "Stream title", album: "Stream album")
        XCTAssertEqual(NowPlaying.merge(stream: stream, document: nil), stream)

        let document = NowPlaying(title: "Doc title", playbackId: "p-1")
        XCTAssertEqual(
            NowPlaying.merge(stream: nil, document: document),
            NowPlaying(title: "Doc title", playbackId: "p-1")
        )
    }

    func testMergeIsNilWhenNeitherSourceHasAnything() {
        XCTAssertNil(NowPlaying.merge(stream: nil, document: nil))
        XCTAssertNil(NowPlaying.merge(stream: NowPlaying(), document: NowPlaying()))
    }
}
