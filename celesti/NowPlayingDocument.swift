import Foundation

/// The v1 now-playing document served at a channel's `nowPlayingUrl`.
/// Unknown fields are ignored and null values decode to nil.
nonisolated struct NowPlayingDocument: Decodable, Equatable, Sendable {
    let title: String?
    let artist: String?
    let album: String?
    let cover: String?

    /// `<base>/now-playing/events`, where `<base>` is the nowPlayingUrl with its last path component removed.
    static func eventsURL(forNowPlayingURL nowPlayingURL: URL) -> URL {
        nowPlayingURL
            .deletingLastPathComponent()
            .appendingPathComponent("now-playing")
            .appendingPathComponent("events")
    }
}

/// Album and cover after merging the document with stream-supplied values.
nonisolated struct NowPlayingAlbumCover: Equatable, Sendable {
    let album: String?
    let cover: String?
}

nonisolated enum NowPlayingMerge {
    /// The document wins for album and cover; stream values fill in only where the document supplies nothing.
    static func albumAndCover(
        document: NowPlayingDocument?,
        streamAlbum: String?,
        streamCover: String?
    ) -> NowPlayingAlbumCover {
        NowPlayingAlbumCover(
            album: document?.album ?? streamAlbum,
            cover: document?.cover ?? streamCover
        )
    }
}
