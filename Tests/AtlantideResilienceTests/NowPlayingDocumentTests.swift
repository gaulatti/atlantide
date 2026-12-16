import Foundation
import Testing
@testable import AtlantideResilience

@Test func v1DocumentDecodesAlbumAndCover() throws {
    let document = try decodeDocument(
        #"{"album":"Blue Hour","cover":"https://covers.example/blue-hour.jpg"}"#
    )

    #expect(document.album == "Blue Hour")
    #expect(document.cover == URL(string: "https://covers.example/blue-hour.jpg"))
}

@Test func unknownFieldsAreIgnored() throws {
    let document = try decodeDocument(
        #"{"version":1,"title":"Ignored","artist":{"name":"Ignored"},"album":"Kept","cover":"https://covers.example/a.jpg","extra":[1,2]}"#
    )

    #expect(document.album == "Kept")
    #expect(document.cover == URL(string: "https://covers.example/a.jpg"))
}

@Test func nullFieldsDecodeAsNil() throws {
    let document = try decodeDocument(#"{"album":null,"cover":null}"#)

    #expect(document.album == nil)
    #expect(document.cover == nil)
}

@Test func wrongTypedFieldsAreDroppedWithoutFailingTheDocument() throws {
    let document = try decodeDocument(#"{"album":12,"cover":["https://covers.example/a.jpg"]}"#)

    #expect(document.album == nil)
    #expect(document.cover == nil)
}

@Test func eventsURLIsBaseWithNowPlayingEventsPath() throws {
    let base = try #require(URL(string: "https://device.example"))

    #expect(NowPlayingDocument.eventsURL(base: base) == URL(string: "https://device.example/now-playing/events"))
}

@Test func eventsURLDerivesFromTheNowPlayingURLBase() throws {
    let nowPlaying = try #require(URL(string: "https://device.example/now-playing.json"))
    let base = NowPlayingDocument.base(ofNowPlayingURL: nowPlaying)

    #expect(NowPlayingDocument.eventsURL(base: base) == URL(string: "https://device.example/now-playing/events"))
}

@Test func eventsURLKeepsANestedBasePath() throws {
    let nowPlaying = try #require(URL(string: "https://device.example/api/now-playing.json"))
    let base = NowPlayingDocument.base(ofNowPlayingURL: nowPlaying)

    #expect(NowPlayingDocument.eventsURL(base: base) == URL(string: "https://device.example/api/now-playing/events"))
}

@Test func documentWinsForAlbumAndCoverWhenNonNil() throws {
    let document = NowPlayingDocument(album: "From JSON", cover: URL(string: "https://covers.example/json.jpg"))

    let merged = NowPlayingMetadata.merge(
        document,
        streamAlbum: "From stream",
        streamCover: URL(string: "https://covers.example/stream.jpg")
    )

    #expect(merged.album == "From JSON")
    #expect(merged.cover == URL(string: "https://covers.example/json.jpg"))
}

@Test func streamValuesFillInWhenTheDocumentHasNoValue() throws {
    let document = NowPlayingDocument(album: nil, cover: nil)

    let merged = NowPlayingMetadata.merge(
        document,
        streamAlbum: "From stream",
        streamCover: URL(string: "https://covers.example/stream.jpg")
    )

    #expect(merged.album == "From stream")
    #expect(merged.cover == URL(string: "https://covers.example/stream.jpg"))
}

@Test func streamValuesAreUsedWhenThereIsNoDocument() {
    let merged = NowPlayingMetadata.merge(nil, streamAlbum: "Only stream", streamCover: nil)

    #expect(merged.album == "Only stream")
    #expect(merged.cover == nil)
}

private func decodeDocument(_ json: String) throws -> NowPlayingDocument {
    try JSONDecoder().decode(NowPlayingDocument.self, from: Data(json.utf8))
}
