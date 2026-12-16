import AVFoundation
import Foundation

/// One timed metadata item, reduced to the fields the now-playing parser reads.
nonisolated struct TimedMetadataEntry: Equatable, Sendable {
    /// The item identifier, such as `icy/StreamTitle` or `id3/TIT2`.
    var identifier: String?
    /// The common key, such as `title`, `artist`, `albumName` or `artwork`.
    var commonKey: String?
    /// The description of a user-defined ID3 frame (`WXXX` or `TXXX`).
    var key: String?
    var value: String?
}

/// Reads the song from an AVPlayer item's timed metadata (gaulatti/atlantide#45): ICY `StreamTitle`
/// on progressive streams, and ID3 frames on HLS.
nonisolated enum NowPlayingParser {
    /// Timed metadata items arrive resolved from `AVPlayerItemMetadataOutput`, so the value is read
    /// synchronously: no isolation hop and no data race on the non-Sendable items.
    static func entries(from items: [AVMetadataItem]) -> [TimedMetadataEntry] {
        items.map { item in
            TimedMetadataEntry(
                identifier: item.identifier?.rawValue,
                // AVFoundation derives the common key, including from a `common/...` identifier.
                commonKey: item.commonKey?.rawValue,
                key: description(of: item),
                value: item.value as? String
            )
        }
    }

    /// The description of a user-defined ID3 frame (`WXXX` or `TXXX`), carried in the item's `info` attribute.
    private static func description(of item: AVMetadataItem) -> String? {
        item.extraAttributes?[.info] as? String
    }

    /// The song in one metadata group. Nil when no entry names a song field.
    static func parse(_ entries: [TimedMetadataEntry]) -> NowPlaying? {
        let song = entries.reduce(NowPlaying()) { song, entry in
            song.filled(by: contribution(of: entry) ?? NowPlaying())
        }
        return song.isEmpty ? nil : song
    }

    /// What one entry says about the song. The identifier decides first, then the common key.
    static func contribution(of entry: TimedMetadataEntry) -> NowPlaying? {
        let value = NowPlaying.cleaned(entry.value)
        switch entry.identifier ?? "" {
        case "icy/StreamTitle":
            return NowPlaying.parseICY(value)
        case "id3/TIT2":
            return value.map { NowPlaying(title: $0) }
        case "id3/TPE1":
            return value.map { NowPlaying(artist: $0) }
        case "id3/TALB":
            return value.map { NowPlaying(album: $0) }
        case "id3/WXXX" where NowPlaying.cleaned(entry.key) == "cover":
            return coverContribution(value)
        case "id3/TXXX" where NowPlaying.cleaned(entry.key) == "palazzo_playback_id":
            return value.map { NowPlaying(playbackId: $0) }
        default:
            break
        }
        switch entry.commonKey ?? "" {
        case "title":
            return NowPlaying.parseICY(value)
        case "artist":
            return value.map { NowPlaying(artist: $0) }
        case "albumName":
            return value.map { NowPlaying(album: $0) }
        case "artwork":
            return coverContribution(value)
        default:
            return nil
        }
    }

    private static func coverContribution(_ value: String?) -> NowPlaying? {
        NowPlaying.cleaned(value)
            .flatMap { URL(string: $0) }
            .map { NowPlaying(coverURL: $0) }
    }
}
