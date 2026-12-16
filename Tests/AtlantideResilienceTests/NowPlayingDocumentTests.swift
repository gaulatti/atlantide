import Foundation
import Testing
@testable import AtlantideResilience

@Suite struct NowPlayingDocumentTests {
    @Test func decodesV1DocumentAndIgnoresUnknownFields() throws {
        let json = """
        {"title":"Song","artist":"Artist","album":"Album","cover":"https://media.invalid/cover.jpg",
         "bitrate":128,"nested":{"ignored":[1,2,3]},"futureField":true}
        """

        let document = try NowPlayingDocument.decode(Data(json.utf8))

        #expect(document == NowPlayingDocument(
            title: "Song",
            artist: "Artist",
            album: "Album",
            cover: "https://media.invalid/cover.jpg"
        ))
    }

    @Test func nullFieldsDecodeAsNil() throws {
        let json = #"{"title":null,"artist":null,"album":null,"cover":null}"#

        let document = try NowPlayingDocument.decode(Data(json.utf8))

        #expect(document == NowPlayingDocument(title: nil, artist: nil, album: nil, cover: nil))
    }

    @Test func missingFieldsDecodeAsNil() throws {
        let document = try NowPlayingDocument.decode(Data(#"{"album":"Only album"}"#.utf8))

        #expect(document.album == "Only album")
        #expect(document.title == nil)
        #expect(document.cover == nil)
    }

    @Test func eventsURLIsDerivedFromTheDocumentBase() throws {
        let root = try #require(URL(string: "https://media.invalid/now-playing.json"))
        let nested = try #require(URL(string: "https://media.invalid/api/now-playing.json?token=abc#frag"))

        #expect(NowPlayingEndpoints.eventsURL(documentURL: root)?.absoluteString == "https://media.invalid/now-playing/events")
        #expect(NowPlayingEndpoints.eventsURL(documentURL: nested)?.absoluteString == "https://media.invalid/api/now-playing/events")
    }

    @Test func documentWinsForAlbumAndCoverOverTheStream() {
        let stream = NowPlayingSnapshot(title: "Stream title", artist: "Stream artist", album: "Stream album", cover: "stream.jpg")
        let document = NowPlayingDocument(title: nil, artist: nil, album: "Document album", cover: "document.jpg")

        let merged = NowPlayingMerge.merge(stream: stream, document: document)

        #expect(merged.album == "Document album")
        #expect(merged.cover == "document.jpg")
        #expect(merged.title == "Stream title")
        #expect(merged.artist == "Stream artist")
    }

    @Test func nullDocumentFieldsKeepTheStreamValuesForAlbumAndCover() {
        let stream = NowPlayingSnapshot(title: nil, artist: nil, album: "Stream album", cover: "stream.jpg")
        let document = NowPlayingDocument(title: "Doc title", artist: "Doc artist", album: nil, cover: nil)

        let merged = NowPlayingMerge.merge(stream: stream, document: document)

        #expect(merged.album == "Stream album")
        #expect(merged.cover == "stream.jpg")
        #expect(merged.title == "Doc title")
        #expect(merged.artist == "Doc artist")
    }

    @Test func mergeWithoutDocumentKeepsTheStream() {
        let stream = NowPlayingSnapshot(title: "T", artist: "A", album: "B", cover: "C")

        #expect(NowPlayingMerge.merge(stream: stream, document: nil) == stream)
    }
}
