import Foundation

/// The v1 now-playing document served at a channel's `nowPlayingUrl`.
///
/// Decoding is lenient: unknown fields are ignored, nulls are allowed, and a value of the
/// wrong type is dropped rather than failing the whole document.
nonisolated struct NowPlayingDocument: Equatable, Sendable {
    let album: String?
    let cover: URL?

    init(album: String?, cover: URL?) {
        self.album = album
        self.cover = cover
    }

    /// `<base>/now-playing/events`, the Server-Sent Events subscription for a document base.
    static func eventsURL(base: URL) -> URL {
        base.appendingPathComponent("now-playing").appendingPathComponent("events")
    }

    /// The base of a now-playing JSON URL: the URL without its last path component.
    static func base(ofNowPlayingURL url: URL) -> URL {
        url.deletingLastPathComponent()
    }
}

extension NowPlayingDocument: Decodable {
    private enum CodingKeys: String, CodingKey {
        case album, cover
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        album = try? container.decodeIfPresent(String.self, forKey: .album)
        let rawCover = try? container.decodeIfPresent(String.self, forKey: .cover)
        cover = rawCover.flatMap { URL(string: $0) }
    }
}

/// The now-playing fields shown for the current channel.
nonisolated struct NowPlayingMetadata: Equatable, Sendable {
    let album: String?
    let cover: URL?

    /// The JSON document wins for album and cover whenever it has a non-nil value;
    /// the stream value is used otherwise.
    static func merge(_ document: NowPlayingDocument?, streamAlbum: String?, streamCover: URL?) -> NowPlayingMetadata {
        NowPlayingMetadata(
            album: document?.album ?? streamAlbum,
            cover: document?.cover ?? streamCover
        )
    }
}
