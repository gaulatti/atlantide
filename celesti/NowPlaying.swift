import Foundation

/// The song a live stream is playing: what the playback view shows and what Control Center publishes
/// (gaulatti/atlantide#45). Every field is optional; a blank value is absent.
nonisolated struct NowPlaying: Equatable, Sendable {
    var title: String?
    var artist: String?
    var album: String?
    var coverURL: URL?
    var playbackId: String?

    var isEmpty: Bool {
        title == nil && artist == nil && album == nil && coverURL == nil && playbackId == nil
    }

    /// "Artist - Title", as the playback view's single title line until it takes artist and album.
    /// Nil without a title.
    var displayTitle: String? {
        guard let title else { return nil }
        return artist.map { "\($0) - \(title)" } ?? title
    }

    /// Trims a metadata value. A blank value is absent.
    static func cleaned(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    /// Parses ICY `StreamTitle` text. `artist - title` splits on the first ` - `; text without the
    /// separator is the title alone.
    static func parseICY(_ streamTitle: String?) -> NowPlaying? {
        guard let text = cleaned(streamTitle) else { return nil }
        guard let separator = text.range(of: " - ") else {
            return NowPlaying(title: text)
        }
        return NowPlaying(
            title: cleaned(String(text[separator.upperBound...])),
            artist: cleaned(String(text[..<separator.lowerBound]))
        )
    }

    /// This value's fields win; `other` fills only the gaps.
    func filled(by other: NowPlaying) -> NowPlaying {
        NowPlaying(
            title: title ?? other.title,
            artist: artist ?? other.artist,
            album: album ?? other.album,
            coverURL: coverURL ?? other.coverURL,
            playbackId: playbackId ?? other.playbackId
        )
    }

    /// Combines the stream's metadata with the channel's now-playing document. The stream gives title
    /// and artist first; the document gives cover and album first (the #45 merge rule). A missing
    /// source falls back to the other. Returns nil when neither source has anything.
    static func merge(stream: NowPlaying?, document: NowPlaying?) -> NowPlaying? {
        let stream = stream ?? NowPlaying()
        let document = document ?? NowPlaying()
        let merged = NowPlaying(
            title: stream.title ?? document.title,
            artist: stream.artist ?? document.artist,
            album: document.album ?? stream.album,
            coverURL: document.coverURL ?? stream.coverURL,
            playbackId: document.playbackId ?? stream.playbackId
        )
        return merged.isEmpty ? nil : merged
    }
}

/// The Palazzo now-playing document, schema v1 (gaulatti/atlantide#45). Readers ignore unknown fields,
/// and every field except `version`, `station` and `kind` may be null.
nonisolated struct NowPlayingDocument: Decodable, Equatable, Sendable {
    nonisolated struct Station: Decodable, Equatable, Sendable {
        let name: String?
    }

    static let supportedVersion = 1

    let version: Int
    let station: Station
    let kind: String
    let title: String?
    let artist: String?
    let album: String?
    let coverUrl: String?
    let playbackId: String?

    var isSupported: Bool {
        version == NowPlayingDocument.supportedVersion
    }

    var nowPlaying: NowPlaying {
        NowPlaying(
            title: NowPlaying.cleaned(title),
            artist: NowPlaying.cleaned(artist),
            album: NowPlaying.cleaned(album),
            coverURL: NowPlaying.cleaned(coverUrl).flatMap { URL(string: $0) },
            playbackId: NowPlaying.cleaned(playbackId)
        )
    }
}
