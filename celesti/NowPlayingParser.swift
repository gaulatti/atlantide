import AVFoundation
import Foundation

/// The now-playing fields a stream announces in its timed metadata (gaulatti/atlantide#45-1).
struct NowPlaying: Equatable, Sendable {
    var title: String? = nil
    var artist: String? = nil
    var album: String? = nil
    var coverURL: URL? = nil
    var playbackId: String? = nil
}

/// What one batch of timed metadata says. `streamTitle` keeps the raw title string the
/// original title filter matched, so existing consumers behave as before.
struct NowPlayingParseResult: Equatable, Sendable {
    var nowPlaying: NowPlaying?
    var streamTitle: String?
    var matchedTitle = false
    var matchedMetadata = false

    /// Writes this batch into the presentation's fields. A batch that matched nothing changes
    /// nothing. A matched batch with only blank values clears the previous now-playing fields.
    func apply(streamTitle: inout String?, nowPlaying: inout NowPlaying?) {
        guard matchedTitle || matchedMetadata || self.streamTitle != nil || self.nowPlaying != nil else { return }
        if matchedTitle || self.streamTitle != nil {
            streamTitle = self.streamTitle
        }
        nowPlaying = self.nowPlaying
    }
}

/// Reads ICY and ID3 metadata from `AVMetadataItem`s.
///
/// - ICY `icy/StreamTitle` (or a `title` common key that is not ID3 TIT2) is split on the first
///   " - " into artist and title. Without a separator the whole value is the title.
/// - ID3 TIT2 is the title, never split, because a real title may contain " - ".
/// - ID3 TPE1 is the artist and TALB the album.
/// - ID3 WXXX with description `cover` is the cover URL. ID3 TXXX with description
///   `palazzo_playback_id` is the playback id.
/// - Common keys `artist`, `albumName` and `artwork` (URL string only) are also read.
///
/// Blank values become nil. Each field takes the first non-nil value in item order.
enum NowPlayingParser {
    private static let icyStreamTitle = "icy/StreamTitle"
    private static let id3Title = "id3/TIT2"
    private static let id3Artist = "id3/TPE1"
    private static let id3Album = "id3/TALB"
    private static let id3CoverFrame = "id3/WXXX"
    private static let id3PlaybackFrame = "id3/TXXX"
    private static let coverDescription = "cover"
    private static let playbackIdDescription = "palazzo_playback_id"

    static func parse(_ items: [AVMetadataItem]) async -> NowPlayingParseResult {
        var nowPlaying = NowPlaying()
        var streamTitle: String?
        var sawStreamTitle = false
        var matchedMetadata = false

        for item in items {
            // stringValue and extraAttributes load asynchronously. key, commonKey and identifier
            // are read as they are: AVFoundation provides no async loader for them.
            let rawValue = try? await item.load(.stringValue)
            let key = item.key as? String
            let commonKey = item.commonKey?.rawValue
            let identifier = item.identifier?.rawValue

            // The first item the original title filter matched supplies streamTitle, even if its
            // value is nil, exactly as MetadataCollector did.
            let matchesStreamTitle = commonKey == "title" || identifier?.localizedCaseInsensitiveContains("title") == true
            if matchesStreamTitle, !sawStreamTitle {
                sawStreamTitle = true
                streamTitle = rawValue
            }

            if identifier == icyStreamTitle || (commonKey == "title" && identifier != id3Title) {
                matchedMetadata = true
                let split = splitICY(rawValue)
                fill(&nowPlaying.artist, split.artist)
                fill(&nowPlaying.title, split.title)
            }

            if [id3Title, id3Artist, id3Album].contains(identifier ?? "") || ["artist", "albumName", "artwork"].contains(commonKey ?? "") {
                matchedMetadata = true
            }
            switch identifier {
            case id3Title:
                fill(&nowPlaying.title, trimmed(rawValue))
            case id3Artist:
                fill(&nowPlaying.artist, trimmed(rawValue))
            case id3Album:
                fill(&nowPlaying.album, trimmed(rawValue))
            case id3CoverFrame:
                if await hasDescription(coverDescription, of: item, key: key) {
                    matchedMetadata = true
                    fill(&nowPlaying.coverURL, url(rawValue))
                }
            case id3PlaybackFrame:
                if await hasDescription(playbackIdDescription, of: item, key: key) {
                    matchedMetadata = true
                    fill(&nowPlaying.playbackId, trimmed(rawValue))
                }
            default:
                break
            }

            switch commonKey {
            case "artist":
                fill(&nowPlaying.artist, trimmed(rawValue))
            case "albumName":
                fill(&nowPlaying.album, trimmed(rawValue))
            case "artwork":
                fill(&nowPlaying.coverURL, url(rawValue))
            default:
                break
            }
        }

        return NowPlayingParseResult(
            nowPlaying: nowPlaying == NowPlaying() ? nil : nowPlaying,
            streamTitle: streamTitle, matchedTitle: sawStreamTitle, matchedMetadata: matchedMetadata
        )
    }

    /// Splits on the first " - " only. Both sides are trimmed and blank sides become nil.
    private static func splitICY(_ raw: String?) -> (artist: String?, title: String?) {
        guard let raw else { return (nil, nil) }
        guard let separator = raw.range(of: " - ") else { return (nil, trimmed(raw)) }
        return (
            trimmed(String(raw[..<separator.lowerBound])),
            trimmed(String(raw[separator.upperBound...]))
        )
    }

    /// Whether a TXXX/WXXX frame carries `expected` as its description. AVFoundation keeps the
    /// description in the `info` extra attribute (AVMetadataFormat.h: "TXXX, WXXX ... carries the
    /// Description"); the item key is the frame id, so it is checked only as a fallback.
    private static func hasDescription(_ expected: String, of item: AVMetadataItem, key: String?) async -> Bool {
        let extras = try? await item.load(.extraAttributes)
        if trimmed(extras?[AVMetadataExtraAttributeKey.info] as? String) == expected {
            return true
        }
        return trimmed(key) == expected
    }

    private static func trimmed(_ value: String?) -> String? {
        guard let value else { return nil }
        let result = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return result.isEmpty ? nil : result
    }

    private static func url(_ value: String?) -> URL? {
        guard let value = trimmed(value) else { return nil }
        return URL(string: value)
    }

    private static func fill<T>(_ field: inout T?, _ candidate: T?) {
        if field == nil {
            field = candidate
        }
    }
}

/// Reads the timed metadata of one player item at a time.
///
/// `AVPlayerItemMetadataOutput` holds its delegate weakly, so the reader keeps the delegate of
/// the current item alive until the next `attach` or `detach`.
@MainActor
final class NowPlayingMetadataReader {
    private var delegate: NowPlayingMetadataDelegate?

    func attach(to item: AVPlayerItem, onResult: @escaping @MainActor (NowPlayingParseResult) -> Void) {
        detach()
        let delegate = NowPlayingMetadataDelegate(onResult: onResult)
        let output = AVPlayerItemMetadataOutput(identifiers: nil)
        output.setDelegate(delegate, queue: DispatchQueue.main)
        item.add(output)
        self.delegate = delegate
    }

    /// Drops the current delegate. A parse still running for it delivers nothing.
    func detach() {
        delegate?.invalidate()
        delegate = nil
    }
}

/// Flattens timed metadata groups and hands the parsed result on, on the main actor.
@MainActor
final class NowPlayingMetadataDelegate: NSObject, AVPlayerItemMetadataOutputPushDelegate {
    private let onResult: @MainActor (NowPlayingParseResult) -> Void
    private var isCurrent = true
    private var generation = 0
    private var deliveredGeneration = 0
    /// The parse started by the latest batch.
    private(set) var latestParse: Task<Void, Never>?

    init(onResult: @escaping @MainActor (NowPlayingParseResult) -> Void) {
        self.onResult = onResult
    }

    func invalidate() {
        isCurrent = false
    }

    /// AVFoundation calls this on the queue given to `setDelegate`, which is the main queue.
    nonisolated func metadataOutput(_ output: AVPlayerItemMetadataOutput, didOutputTimedMetadataGroups groups: [AVTimedMetadataGroup], from playerItemTrack: AVPlayerItemTrack?) {
        nonisolated(unsafe) let items = groups.flatMap(\.items)
        guard !items.isEmpty else { return }

        MainActor.assumeIsolated {
            generation += 1
            let batch = generation
            latestParse = Task {
                let result = await NowPlayingParser.parse(items)
                guard result.matchedTitle || result.matchedMetadata else { return }
                // A newer batch supersedes this one only if it recognizes metadata. Wait for
                // newer parses before deciding, since frame descriptions also load asynchronously.
                if batch < generation {
                    await latestParse?.value
                }
                // The item may have been replaced while its values loaded.
                guard isCurrent, batch > deliveredGeneration else { return }
                deliveredGeneration = batch
                onResult(result)
            }
        }
    }
}
