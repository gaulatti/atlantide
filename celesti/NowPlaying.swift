import Foundation

struct NowPlaying: Equatable, Sendable {
    var title: String?
    var artist: String?
    var album: String?
    var coverURL: URL?
    var playbackId: String?

    static func merging(stream: NowPlaying?, document: NowPlayingDocument?) -> NowPlaying? {
        guard stream != nil || document != nil else { return nil }
        return NowPlaying(
            title: stream?.title ?? document?.title,
            artist: stream?.artist ?? document?.artist,
            album: document?.album ?? stream?.album,
            coverURL: document?.coverURL ?? stream?.coverURL,
            playbackId: stream?.playbackId ?? document?.playbackId
        )
    }
}

struct NowPlayingPresentationSnapshot: Equatable, Sendable {
    var streamTitle: String?
    var nowPlaying: NowPlaying?
}

enum NowPlayingPresentationUpdate {
    static func apply(streamTitle: String?, stream: NowPlaying?, document: NowPlayingDocument?, to current: NowPlayingPresentationSnapshot) -> NowPlayingPresentationSnapshot {
        // A stream update replaces the stream-derived fields rather than filling gaps from the previous item: a spot
        // carries the station name and no artist, so the previous song's artist must not survive it. A nil stream
        // (no structured items in the group) keeps the current value.
        return NowPlayingPresentationSnapshot(
            streamTitle: streamTitle ?? current.streamTitle,
            nowPlaying: NowPlaying.merging(stream: stream, document: document) ?? current.nowPlaying
        )
    }
}

struct NowPlayingDocument: Decodable, Equatable, Sendable {
    struct Station: Decodable, Equatable, Sendable { let name: String }
    let version: Int
    let station: Station
    let kind: String
    let title: String?
    let artist: String?
    let album: String?
    let coverURL: URL?
    let startedAt: Date?
    let durationSeconds: Double?
    let playbackId: String?

    enum CodingKeys: String, CodingKey {
        case version, station, kind, title, artist, album, coverURL = "coverUrl", startedAt, durationSeconds, playbackId
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decode(Int.self, forKey: .version)
        station = try c.decode(Station.self, forKey: .station)
        kind = try c.decode(String.self, forKey: .kind)
        title = try c.decodeIfPresent(String.self, forKey: .title)
        artist = try c.decodeIfPresent(String.self, forKey: .artist)
        album = try c.decodeIfPresent(String.self, forKey: .album)
        coverURL = try c.decodeIfPresent(URL.self, forKey: .coverURL)
        startedAt = try c.decodeIfPresent(Date.self, forKey: .startedAt)
        durationSeconds = try c.decodeIfPresent(Double.self, forKey: .durationSeconds)
        playbackId = try c.decodeIfPresent(String.self, forKey: .playbackId)
    }

    var nowPlaying: NowPlaying? {
        guard version == 1 else { return nil }
        return NowPlaying(title: title, artist: artist, album: album, coverURL: coverURL, playbackId: playbackId)
    }
}
