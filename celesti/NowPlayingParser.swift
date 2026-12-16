import AVFoundation
import Foundation

/// What a batch of timed metadata says about the song.
nonisolated struct NowPlayingParseResult: Equatable, Sendable {
    /// The title as the stream sent it, before any artist split. Shown on the playback view.
    let streamTitle: String?
    /// The fields Celesti publishes.
    let nowPlaying: NowPlaying

    /// False for a batch that says nothing about the song, such as an HLS `PRIV` timestamp frame.
    var hasSongMetadata: Bool { streamTitle != nil || nowPlaying != NowPlaying() }
}

nonisolated extension AVPlayerItem {
    /// Adds an output that hands this item's timed metadata to `collector` on the main queue. Every
    /// item that replaces the playing one needs it, or song changes stop arriving. The output holds
    /// the collector weakly, so the caller keeps it alive.
    @discardableResult
    func addNowPlayingMetadataOutput(
        reportingTo collector: any AVPlayerItemMetadataOutputPushDelegate
    ) -> AVPlayerItemMetadataOutput {
        let output = AVPlayerItemMetadataOutput(identifiers: nil)
        output.setDelegate(collector, queue: DispatchQueue.main)
        add(output)
        return output
    }
}

/// Reads now-playing fields from the timed metadata an AVPlayerItem delivers: ICY `StreamTitle`
/// and ID3 frames (`TIT2`, `TPE1`, `TALB`, `WXXX`, `TXXX`), plus the common keys.
/// ID3 and common keys win; ICY only fills fields they leave empty. Blank values are nil.
nonisolated enum NowPlayingParser {
    static func parse(_ items: [AVMetadataItem]) async -> NowPlayingParseResult {
        var id3Title: String?
        var id3Artist: String?
        var id3Album: String?
        var cover: URL?
        var playbackId: String?
        var commonTitle: String?
        var commonArtist: String?
        var commonAlbum: String?
        var icyStreamTitle: String?

        for item in items {
            let identifier = item.identifier?.rawValue
            let keySpace = item.keySpace?.rawValue
            let commonKey = item.commonKey?.rawValue
            let raw = (try? await item.load(.stringValue)) ?? nil
            let text = nowPlayingText(raw)

            // AVFoundation also reports an ICY StreamTitle as the common title. Handle it here and
            // skip the common keys, or the unsplit "Artist - Title" would win over the split.
            if identifier == "icy/StreamTitle" || (keySpace == "icy" && item.key as? String == "StreamTitle") {
                // Kept untrimmed until it is split: " - Title" has a blank artist, not a dash in its title.
                if text != nil {
                    icyStreamTitle = icyStreamTitle ?? raw
                }
                continue
            }

            switch identifier {
            case "id3/TIT2": id3Title = id3Title ?? text
            case "id3/TPE1": id3Artist = id3Artist ?? text
            case "id3/TALB": id3Album = id3Album ?? text
            case "id3/WXXX": cover = cover ?? webURL(text)
            case "id3/TXXX":
                // AVFoundation carries the frame's description in the `info` extra attribute.
                let extras = try? await item.load(.extraAttributes)
                if nowPlayingText(extras?[.info] as? String) == "palazzo_playback_id" {
                    playbackId = playbackId ?? text
                }
            default: break
            }

            switch commonKey {
            case "title": commonTitle = commonTitle ?? text
            case "artist": commonArtist = commonArtist ?? text
            case "albumName": commonAlbum = commonAlbum ?? text
            default: break
            }
        }

        let icy = icyStreamTitle.map(splitICYStreamTitle) ?? (artist: nil, title: nil)
        let nowPlaying = NowPlaying(
            title: id3Title ?? commonTitle ?? icy.title,
            artist: id3Artist ?? commonArtist ?? icy.artist,
            album: id3Album ?? commonAlbum,
            coverURL: cover,
            playbackId: playbackId
        )
        let streamTitle = nowPlayingText(icyStreamTitle) ?? id3Title ?? commonTitle
        return NowPlayingParseResult(streamTitle: streamTitle, nowPlaying: nowPlaying)
    }

    /// Splits `Artist - Title` on the first " - ". Without the separator the whole text is the title.
    static func splitICYStreamTitle(_ raw: String) -> (artist: String?, title: String?) {
        guard let separator = raw.range(of: " - ") else {
            return (artist: nil, title: nowPlayingText(raw))
        }
        return (
            artist: nowPlayingText(String(raw[..<separator.lowerBound])),
            title: nowPlayingText(String(raw[separator.upperBound...]))
        )
    }
}
