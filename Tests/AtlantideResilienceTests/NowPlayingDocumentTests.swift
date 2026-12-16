import Foundation
import Testing
@testable import AtlantideResilience

@Test func v1DocumentIgnoresUnknownFieldsAndAllowsNulls() throws {
    let document = try JSONDecoder().decode(
        NowPlayingDocument.self,
        from: Data(
            """
            {"title":"Song","artist":null,"album":"Album","cover":"https://media.invalid/cover.jpg","version":1,"unknown":{"nested":[1,2]}}
            """.utf8
        )
    )

    #expect(document == NowPlayingDocument(
        title: "Song",
        artist: nil,
        album: "Album",
        cover: "https://media.invalid/cover.jpg"
    ))
}

@Test func v1DocumentWithOnlyNullFieldsDecodesToNilValues() throws {
    let document = try JSONDecoder().decode(
        NowPlayingDocument.self,
        from: Data(#"{"title":null,"artist":null,"album":null,"cover":null}"#.utf8)
    )

    #expect(document == NowPlayingDocument(title: nil, artist: nil, album: nil, cover: nil))
}

@Test func eventsURLIsTheNowPlayingBaseWithEventsAppended() {
    let root = URL(string: "https://media.invalid/now-playing.json")!
    let prefixed = URL(string: "https://media.invalid/palazzo/now-playing.json")!

    #expect(NowPlayingDocument.eventsURL(forNowPlayingURL: root)
        == URL(string: "https://media.invalid/now-playing/events"))
    #expect(NowPlayingDocument.eventsURL(forNowPlayingURL: prefixed)
        == URL(string: "https://media.invalid/palazzo/now-playing/events"))
}

@Test func documentAlbumAndCoverWinOverStreamValues() {
    let document = NowPlayingDocument(
        title: nil,
        artist: nil,
        album: "Document album",
        cover: "https://media.invalid/document.jpg"
    )

    let merged = NowPlayingMerge.albumAndCover(
        document: document,
        streamAlbum: "Stream album",
        streamCover: "https://media.invalid/stream.jpg"
    )

    #expect(merged == NowPlayingAlbumCover(
        album: "Document album",
        cover: "https://media.invalid/document.jpg"
    ))
}

@Test func streamAlbumAndCoverFillOnlyWhereTheDocumentIsSilent() {
    let document = NowPlayingDocument(title: "Song", artist: nil, album: nil, cover: nil)

    let merged = NowPlayingMerge.albumAndCover(
        document: document,
        streamAlbum: "Stream album",
        streamCover: "https://media.invalid/stream.jpg"
    )

    #expect(merged == NowPlayingAlbumCover(
        album: "Stream album",
        cover: "https://media.invalid/stream.jpg"
    ))
}

@Test func mergeWithoutAnyDocumentKeepsOnlyStreamValues() {
    let merged = NowPlayingMerge.albumAndCover(document: nil, streamAlbum: nil, streamCover: nil)

    #expect(merged == NowPlayingAlbumCover(album: nil, cover: nil))
}
