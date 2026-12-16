import Foundation
import Testing
@testable import AtlantideResilience

private func decodeDocument(_ json: String) throws -> NowPlayingDocument {
    try JSONDecoder().decode(NowPlayingDocument.self, from: Data(json.utf8))
}

@Test func v1DocumentDecodesEveryField() throws {
    let document = try decodeDocument(
        """
        {
          "version": 1,
          "station": {"name": "Palazzo Radio"},
          "kind": "song",
          "title": "Night Drive",
          "artist": "Sample Artist",
          "album": "Sample Album",
          "coverUrl": "https://img.example/cover.jpg",
          "startedAt": "2026-12-16T10:00:00Z",
          "durationSeconds": 212.5,
          "playbackId": "pb-123"
        }
        """
    )

    #expect(document.version == 1)
    #expect(document.station.name == "Palazzo Radio")
    #expect(document.kind == .song)
    #expect(document.title == "Night Drive")
    #expect(document.artist == "Sample Artist")
    #expect(document.album == "Sample Album")
    #expect(document.coverUrl == "https://img.example/cover.jpg")
    #expect(document.startedAt == "2026-12-16T10:00:00Z")
    #expect(document.durationSeconds == 212.5)
    #expect(document.playbackId == "pb-123")
}

@Test func everyKindInTheV1SchemaDecodes() throws {
    for kind in ["song", "spot", "filler", "live", "idle"] {
        let document = try decodeDocument(#"{"version":1,"station":{"name":"S"},"kind":"\#(kind)"}"#)
        #expect(document.kind.rawValue == kind)
    }
}

@Test func unknownFieldsAreIgnored() throws {
    let document = try decodeDocument(
        """
        {"version":1,"station":{"name":"S","bitrate":128},"kind":"live","futureField":{"nested":true},"title":"T"}
        """
    )

    #expect(document.kind == .live)
    #expect(document.title == "T")
}

@Test func nullsAreAllowedForEveryNullableField() throws {
    let document = try decodeDocument(
        """
        {
          "version": 1,
          "station": {"name": null},
          "kind": "idle",
          "title": null,
          "artist": null,
          "album": null,
          "coverUrl": null,
          "startedAt": null,
          "durationSeconds": null,
          "playbackId": null
        }
        """
    )

    #expect(document.station.name == nil)
    #expect(document.title == nil)
    #expect(document.artist == nil)
    #expect(document.album == nil)
    #expect(document.coverUrl == nil)
    #expect(document.startedAt == nil)
    #expect(document.durationSeconds == nil)
    #expect(document.playbackId == nil)
}

@Test func absentOptionalFieldsDecodeAsNil() throws {
    let document = try decodeDocument(#"{"version":1,"station":{},"kind":"spot"}"#)

    #expect(document.station.name == nil)
    #expect(document.album == nil)
    #expect(document.kind == .spot)
}

@Test func missingRequiredFieldFailsToDecode() {
    #expect(throws: (any Error).self) {
        try decodeDocument(#"{"station":{"name":"S"},"kind":"song"}"#)
    }
    #expect(throws: (any Error).self) {
        try decodeDocument(#"{"version":1,"kind":"song"}"#)
    }
    #expect(throws: (any Error).self) {
        try decodeDocument(#"{"version":1,"station":{"name":"S"}}"#)
    }
}

@Test func eventsURLIsDerivedFromTheDocumentBase() throws {
    let nowPlayingURL = try #require(URL(string: "https://mattone.example/now-playing.json"))
    let base = NowPlayingDocument.base(for: nowPlayingURL)

    #expect(base.absoluteString == "https://mattone.example/")
    #expect(NowPlayingDocument.eventsURL(base: base).absoluteString == "https://mattone.example/now-playing/events")
}

@Test func eventsURLKeepsAPathPrefix() throws {
    let nowPlayingURL = try #require(URL(string: "https://mattone.example/api/v1/now-playing.json"))

    let eventsURL = NowPlayingDocument.eventsURL(base: NowPlayingDocument.base(for: nowPlayingURL))

    #expect(eventsURL.absoluteString == "https://mattone.example/api/v1/now-playing/events")
}

@Test func documentAlbumAndCoverWinOverStreamValues() throws {
    let document = try decodeDocument(
        #"{"version":1,"station":{"name":"S"},"kind":"song","album":"Document Album","coverUrl":"https://img.example/doc.jpg"}"#
    )

    let merged = NowPlayingDocument.merge(
        document: document,
        streamAlbum: "Stream Album",
        streamCover: "https://img.example/stream.jpg"
    )

    #expect(merged == NowPlayingMetadata(album: "Document Album", coverUrl: "https://img.example/doc.jpg"))
}

@Test func streamValuesFillInWhenTheDocumentHasNoAlbumOrCover() throws {
    let document = try decodeDocument(#"{"version":1,"station":{"name":"S"},"kind":"song","album":null,"coverUrl":null}"#)

    let merged = NowPlayingDocument.merge(
        document: document,
        streamAlbum: "Stream Album",
        streamCover: "https://img.example/stream.jpg"
    )

    #expect(merged == NowPlayingMetadata(album: "Stream Album", coverUrl: "https://img.example/stream.jpg"))
}

@Test func streamValuesAreUsedWhenThereIsNoDocument() {
    let merged = NowPlayingDocument.merge(
        document: nil,
        streamAlbum: "Stream Album",
        streamCover: nil
    )

    #expect(merged == NowPlayingMetadata(album: "Stream Album", coverUrl: nil))
}
