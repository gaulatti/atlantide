import AVFoundation

/// What a live stream says is playing now (#45-1). Streams fill different subsets of these fields.
nonisolated struct NowPlaying: Equatable, Sendable {
    var title: String?
    var artist: String?
    var album: String?
    var coverURL: URL?
    var playbackId: String?
}

/// One timed metadata item, reduced to the fields the parser reads. `NowPlayingParser.read` fills it
/// from `AVTimedMetadataGroup` items; tests may also fill it directly.
nonisolated struct NowPlayingMetadataItem: Equatable, Sendable {
    /// The format identifier, for example `icy/StreamTitle`, `id3/TIT2`, `id3/WXXX` or `id3/TXXX`.
    var identifier: String?
    /// The common key, for example `title`, `artist`, `albumName` or `artwork`.
    var commonKey: String?
    /// The description of an ID3 user frame (`TXXX`, `WXXX`). AVFoundation exposes it in the item's
    /// extra attributes (the `info` key); the item's own `key` is only the frame id.
    var frameDescription: String?
    /// The item's string value.
    var stringValue: String?

    init(identifier: String? = nil, commonKey: String? = nil, frameDescription: String? = nil, stringValue: String? = nil) {
        self.identifier = identifier
        self.commonKey = commonKey
        self.frameDescription = frameDescription
        self.stringValue = stringValue
    }
}

/// Builds `NowPlaying` from a stream's timed metadata (#45-1). It is a pure function: the caller
/// supplies the items, so every rule is testable without a player.
///
/// Sources, in precedence order:
/// - ID3: `id3/TIT2` (title), `id3/TPE1` (artist), `id3/TALB` (album), `id3/WXXX` with description
///   `cover` (cover URL), `id3/TXXX` with description `palazzo_playback_id` (playback id).
/// - ICY: the `icy/StreamTitle` identifier, or the `title` common key on a progressive stream that
///   carries no ID3 title frame. That text is split on the first ` - ` into artist and title.
/// - Common keys: `title`, `artist`, `albumName` and `artwork` fill what the sources above leave empty.
///
/// Blank values are ignored, and an item with a blank value does not hide a later matching item.
nonisolated enum NowPlayingParser {
    static func parse(_ items: [NowPlayingMetadataItem]) -> NowPlaying? {
        let id3Title = firstText(items) { $0.identifier == "id3/TIT2" }
        let id3Artist = firstText(items) { $0.identifier == "id3/TPE1" }
        let id3Album = firstText(items) { $0.identifier == "id3/TALB" }
        let coverText = firstText(items) { $0.identifier == "id3/WXXX" && $0.frameDescription == "cover" }
        let playbackId = firstText(items) { $0.identifier == "id3/TXXX" && $0.frameDescription == "palazzo_playback_id" }

        let commonTitle = firstText(items) { $0.commonKey == "title" }
        let commonArtist = firstText(items) { $0.commonKey == "artist" }
        let commonAlbum = firstText(items) { $0.commonKey == "albumName" }
        let commonArtwork = firstText(items) { $0.commonKey == "artwork" }

        let icyText = firstText(items) { $0.identifier == "icy/StreamTitle" }
            ?? (id3Title == nil ? commonTitle : nil)
        let icy = icyText.map(splitArtistTitle)

        let nowPlaying = NowPlaying(
            title: id3Title ?? icy?.title,
            artist: id3Artist ?? icy?.artist ?? commonArtist,
            album: id3Album ?? commonAlbum,
            coverURL: (coverText ?? commonArtwork).flatMap { URL(string: $0) },
            playbackId: playbackId
        )

        let isEmpty = nowPlaying.title == nil
            && nowPlaying.artist == nil
            && nowPlaying.album == nil
            && nowPlaying.coverURL == nil
            && nowPlaying.playbackId == nil
        return isEmpty ? nil : nowPlaying
    }

    /// Splits ICY text on the first ` - `. Text without a usable separator stays whole as the title.
    private static func splitArtistTitle(_ text: String) -> (artist: String?, title: String?) {
        guard let separator = text.range(of: " - ") else { return (nil, text) }
        let artist = clean(String(text[..<separator.lowerBound]))
        let title = clean(String(text[separator.upperBound...]))
        guard let artist, let title else { return (nil, text) }
        return (artist, title)
    }

    /// The trimmed string value of the first item that matches and has text.
    private static func firstText(
        _ items: [NowPlayingMetadataItem],
        where matches: (NowPlayingMetadataItem) -> Bool
    ) -> String? {
        for item in items where matches(item) {
            if let text = clean(item.stringValue) { return text }
        }
        return nil
    }

    private static func clean(_ text: String?) -> String? {
        guard let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }
}

/// Reading `AVTimedMetadataGroup` items (#45-1). Only the AVFoundation reads happen here; the rules
/// stay in `parse`, so the player's metadata delegate is a thin hand-off.
extension NowPlayingParser {
    /// What the stream says is playing now, read from the timed metadata groups of a player item.
    nonisolated static func read(_ groups: [AVTimedMetadataGroup]) async -> NowPlaying? {
        var items: [NowPlayingMetadataItem] = []
        for item in groups.flatMap(\.items) {
            items.append(await readItem(item))
        }
        return parse(items)
    }

    /// For ID3 user frames the item's key is only the frame id (`WXXX`, `TXXX`); the description is
    /// carried in the extra attributes under the `info` key (the named constant is unavailable on tvOS).
    nonisolated private static func readItem(_ item: AVMetadataItem) async -> NowPlayingMetadataItem {
        let extra = try? await item.load(.extraAttributes)
        return NowPlayingMetadataItem(
            identifier: item.identifier?.rawValue,
            commonKey: item.commonKey?.rawValue,
            frameDescription: extra?[AVMetadataExtraAttributeKey(rawValue: "info")] as? String,
            stringValue: try? await item.load(.stringValue)
        )
    }
}
