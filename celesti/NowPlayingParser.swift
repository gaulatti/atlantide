import AVFoundation
import Foundation

/// Reads the timed metadata of a stream (ICY, ID3 and common keys) into a NowPlaying value.
///
/// Each field takes the first non-blank value in item order. An ICY `StreamTitle` or a common title
/// splits on the first " - " into artist and title. An ID3 TIT2 is never split, because a real title
/// may contain " - ". Blank values are ignored.
nonisolated enum NowPlayingParser {
    static let titleSeparator = " - "
    static let playbackIdDescription = "palazzo_playback_id"
    static let coverDescription = "cover"

    static func parse(_ items: [AVMetadataItem]) async -> NowPlaying {
        var result = NowPlaying()
        for item in items {
            guard let value = nonBlank(try? await item.load(.stringValue)) else { continue }
            await apply(value, of: item, to: &result)
        }
        return result
    }

    private static func apply(_ value: String, of item: AVMetadataItem, to result: inout NowPlaying) async {
        if item.identifier == .id3MetadataTitleDescription {
            result.title = result.title ?? value
        } else if item.identifier == .id3MetadataLeadPerformer {
            result.artist = result.artist ?? value
        } else if item.identifier == .id3MetadataAlbumTitle {
            result.album = result.album ?? value
        } else if item.identifier == .id3MetadataUserURL {
            if await description(of: item)?.lowercased() == coverDescription {
                result.coverURL = result.coverURL ?? webURL(value)
            }
        } else if item.identifier == .id3MetadataUserText {
            if await description(of: item) == playbackIdDescription {
                result.playbackId = result.playbackId ?? value
            }
        } else if item.identifier == .icyMetadataStreamTitle || item.commonKey == .commonKeyTitle {
            let split = splitTitle(value)
            result.artist = result.artist ?? split.artist
            result.title = result.title ?? split.title
        } else if item.commonKey == .commonKeyArtist {
            result.artist = result.artist ?? value
        } else if item.commonKey == .commonKeyAlbumName {
            result.album = result.album ?? value
        } else if item.commonKey == .commonKeyArtwork {
            result.coverURL = result.coverURL ?? webURL(value)
        }
    }

    /// The description of an ID3 user frame (TXXX, WXXX). AVFoundation keeps it in the info attribute;
    /// the key is the frame id, so it is only a fallback.
    private static func description(of item: AVMetadataItem) async -> String? {
        let attributes = try? await item.load(.extraAttributes)
        if let info = nonBlank(attributes?[.info] as? String) {
            return info
        }
        return nonBlank(item.key as? String)
    }

    private static func splitTitle(_ text: String) -> (artist: String?, title: String?) {
        guard let range = text.range(of: titleSeparator) else {
            return (nil, text)
        }
        return (
            nonBlank(String(text[..<range.lowerBound])),
            nonBlank(String(text[range.upperBound...]))
        )
    }

    /// Cover art is fetched by the publisher, so only http and https URLs are kept.
    private static func webURL(_ text: String) -> URL? {
        guard let url = URL(string: text),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            return nil
        }
        return url
    }

    private static func nonBlank(_ text: String?) -> String? {
        guard let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }
}
