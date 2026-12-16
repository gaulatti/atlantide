import AVFoundation
import Foundation

/// Now-playing details read from a stream's timed metadata. A field is nil when the stream does not carry it.
struct NowPlaying: Equatable, Sendable {
    var title: String?
    var artist: String?
    var album: String?
    var coverURL: URL?
    var playbackId: String?
}

/// One timed metadata item with its values already loaded, so parsing needs no AVFoundation objects.
struct NowPlayingMetadataEntry: Equatable, Sendable {
    var identifier: String?
    var commonKey: String?
    var stringValue: String?
    var dataValue: Data?
    /// The ID3 description of a WXXX or TXXX frame, read from the item's extra attributes.
    var description: String?
}

/// Turns timed metadata (ICY and ID3 frames, plus common keys) into a `NowPlaying`.
enum NowPlayingParser {
    static let streamTitleIdentifier = "icy/StreamTitle"
    static let titleFrameIdentifier = "id3/TIT2"
    static let artistFrameIdentifier = "id3/TPE1"
    static let albumFrameIdentifier = "id3/TALB"
    static let urlFrameIdentifier = "id3/WXXX"
    static let userTextFrameIdentifier = "id3/TXXX"
    static let coverDescription = "cover"
    static let playbackIdDescription = "palazzo_playback_id"

    /// Loads the values of each item and parses them. Returns nil when no field is present.
    @MainActor
    static func parse(_ items: [AVMetadataItem]) async -> NowPlaying? {
        var entries: [NowPlayingMetadataEntry] = []
        entries.reserveCapacity(items.count)
        for item in items {
            entries.append(await entry(for: item))
        }
        return parse(entries: entries)
    }

    /// Parses already-loaded entries. Frames take priority over ICY, and ICY over common keys.
    static func parse(entries: [NowPlayingMetadataEntry]) -> NowPlaying? {
        let streamTitle = entries.first { $0.identifier == streamTitleIdentifier }
            ?? entries.first { isProgressiveTitle($0) }
        let (icyArtist, icyTitle) = splitStreamTitle(rawText(streamTitle) ?? "")

        let plainCommonTitle = entries.first { $0.commonKey == "title" && !isProgressiveTitle($0) }
        let plainCommonArtist = entries.first { $0.commonKey == "artist" }
        let commonAlbum = entries.first { $0.commonKey == "albumName" }
        let commonArtwork = entries.first { $0.commonKey == "artwork" }

        let title = text(entries.first { $0.identifier == titleFrameIdentifier })
            ?? icyTitle
            ?? text(plainCommonTitle)
        let artist = text(entries.first { $0.identifier == artistFrameIdentifier })
            ?? icyArtist
            ?? text(plainCommonArtist)
        let album = text(entries.first { $0.identifier == albumFrameIdentifier })
            ?? text(commonAlbum)
        let coverURL = url(from: entries.first { $0.identifier == urlFrameIdentifier && matches($0.description, coverDescription) })
            ?? url(from: commonArtwork)
        let playbackId = text(entries.first { $0.identifier == userTextFrameIdentifier && matches($0.description, playbackIdDescription) })

        let parsed = NowPlaying(title: title, artist: artist, album: album, coverURL: coverURL, playbackId: playbackId)
        let isEmpty = title == nil && artist == nil && album == nil && coverURL == nil && playbackId == nil
        return isEmpty ? nil : parsed
    }

    /// Splits an ICY stream title on its first " - " into artist and title. Blank parts become nil.
    static func splitStreamTitle(_ raw: String) -> (artist: String?, title: String?) {
        guard let separator = raw.range(of: " - ") else {
            return (nil, clean(raw))
        }
        return (clean(String(raw[..<separator.lowerBound])), clean(String(raw[separator.upperBound...])))
    }

    @MainActor
    private static func entry(for item: AVMetadataItem) async -> NowPlayingMetadataEntry {
        let stringValue = try? await item.load(.stringValue)
        let dataValue = try? await item.load(.dataValue)
        let attributes = try? await item.load(.extraAttributes)
        return NowPlayingMetadataEntry(
            identifier: item.identifier?.rawValue,
            commonKey: item.commonKey?.rawValue,
            stringValue: stringValue,
            dataValue: dataValue,
            description: attributes?[.info] as? String
        )
    }

    /// An ICY title, either the `icy/StreamTitle` identifier or a `title` common key without a frame identifier.
    private static func isProgressiveTitle(_ entry: NowPlayingMetadataEntry) -> Bool {
        guard entry.commonKey == "title" else { return false }
        return entry.identifier == nil || entry.identifier?.hasPrefix("icy/") == true
    }

    /// The entry's text, taken from its string value or else decoded from its data value. Not trimmed.
    private static func rawText(_ entry: NowPlayingMetadataEntry?) -> String? {
        guard let entry else { return nil }
        if let stringValue = entry.stringValue, clean(stringValue) != nil {
            return stringValue
        }
        guard let data = entry.dataValue,
              let decoded = String(data: data, encoding: .utf8),
              clean(decoded) != nil else { return nil }
        return decoded
    }

    private static func text(_ entry: NowPlayingMetadataEntry?) -> String? {
        clean(rawText(entry))
    }

    private static func url(from entry: NowPlayingMetadataEntry?) -> URL? {
        guard let value = text(entry), let url = URL(string: value), url.scheme != nil else { return nil }
        return url
    }

    private static func matches(_ description: String?, _ expected: String) -> Bool {
        clean(description)?.caseInsensitiveCompare(expected) == .orderedSame
    }

    /// Trims whitespace and NUL padding, and returns nil when nothing is left.
    private static func clean(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\0")))
        return trimmed.isEmpty ? nil : trimmed
    }
}

/// Receives a player item's timed metadata and reports what `NowPlayingParser` reads from it.
/// `output` holds its delegate weakly, so the caller must keep the collector while the item plays.
@MainActor
final class NowPlayingCollector: NSObject, @preconcurrency AVPlayerItemMetadataOutputPushDelegate {
    let output = AVPlayerItemMetadataOutput(identifiers: nil)
    private let onStreamTitle: (String?) -> Void
    private let onNowPlaying: (NowPlaying) -> Void

    init(onStreamTitle: @escaping (String?) -> Void, onNowPlaying: @escaping (NowPlaying) -> Void) {
        self.onStreamTitle = onStreamTitle
        self.onNowPlaying = onNowPlaying
        super.init()
        // The main queue keeps the delegate callback on the main actor.
        output.setDelegate(self, queue: .main)
    }

    func metadataOutput(_ output: AVPlayerItemMetadataOutput, didOutputTimedMetadataGroups groups: [AVTimedMetadataGroup], from playerItemTrack: AVPlayerItemTrack?) {
        let items = groups.flatMap(\.items)
        Task { await collect(items) }
    }

    /// Reports one batch. The stream title changes only when the batch has a title item, and
    /// now-playing only when it has a recognised field, so unrelated frames keep the current song.
    func collect(_ items: [AVMetadataItem]) async {
        let titleItem = items.first { item in
            item.commonKey?.rawValue == "title" ||
            item.identifier?.rawValue.localizedCaseInsensitiveContains("title") == true
        }
        let streamTitle = try? await titleItem?.load(.stringValue)
        let nowPlaying = await NowPlayingParser.parse(items)

        if titleItem != nil {
            onStreamTitle(streamTitle)
        }
        if let nowPlaying {
            onNowPlaying(nowPlaying)
        }
    }
}
