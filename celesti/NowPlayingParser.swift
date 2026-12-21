import AVFoundation
import Foundation

/// AVFoundation metadata items are not Sendable. The batch is created once per delegate callback, read-only,
/// and handed from the delegate to the main actor exactly once, so the unchecked conformance is confined to it.
private struct MetadataBatch: @unchecked Sendable {
    let items: [AVMetadataItem]
    let titleItem: AVMetadataItem?
}

final class MetadataCollector: NSObject, AVPlayerItemMetadataOutputPushDelegate {
    private let onMetadata: ([AVMetadataItem], String?, Bool) -> Void

    init(onMetadata: @escaping ([AVMetadataItem], String?, Bool) -> Void) {
        self.onMetadata = onMetadata
    }

    func metadataOutput(_ output: AVPlayerItemMetadataOutput, didOutputTimedMetadataGroups groups: [AVTimedMetadataGroup], from playerItemTrack: AVPlayerItemTrack?) {
        let items = groups.flatMap(\.items)
        let titleItem = items.first { item in
            item.commonKey?.rawValue == "title" ||
            item.identifier?.rawValue.localizedCaseInsensitiveContains("title") == true
        }
        guard titleItem != nil || !items.isEmpty else { return }

        let batch = MetadataBatch(items: items, titleItem: titleItem)
        Task {
            let title: String?
            if let titleItem = batch.titleItem {
                title = try? await titleItem.load(.stringValue)
            } else {
                title = nil
            }
            await MainActor.run {
                self.onMetadata(batch.items, title, batch.titleItem != nil)
            }
        }
    }
}

struct NowPlaying: Equatable {
    var title: String?
    var artist: String?
    var album: String?
    var coverURL: URL?
    var playbackId: String?
}

enum NowPlayingParser {
    static func apply(_ items: [AVMetadataItem], rawTitle: String?, hasTitle: Bool,
                      streamTitle: inout String?, nowPlaying: inout NowPlaying?) {
        if hasTitle { streamTitle = rawTitle }
        nowPlaying = parse(items)
    }

    static func parse(_ items: [AVMetadataItem]) -> NowPlaying {
        var result = NowPlaying(title: nil, artist: nil, album: nil, coverURL: nil, playbackId: nil)

        for item in items {
            guard let value = nonblankString(item.value) else { continue }
            let identifier = item.identifier?.rawValue.lowercased() ?? ""
            let commonKey = item.commonKey?.rawValue.lowercased()

            if identifier == "icy/streamtitle" {
                fillTitleAndArtist(value, into: &result)
            } else if identifier == "id3/tit2" {
                fill(&result.title, with: value)
            } else if identifier == "id3/tpe1" {
                fill(&result.artist, with: value)
            } else if identifier == "id3/talb" {
                fill(&result.album, with: value)
            } else if identifier == "id3/wxxx", description(of: item) == "cover" {
                if result.coverURL == nil, let url = URL(string: value), url.scheme != nil {
                    result.coverURL = url
                }
            } else if identifier == "id3/txxx", description(of: item) == "palazzo_playback_id" {
                fill(&result.playbackId, with: value)
            } else if commonKey == "title" {
                if identifier != "id3/tit2" { fillTitleAndArtist(value, into: &result) }
            } else if commonKey == "artist" {
                fill(&result.artist, with: value)
            } else if commonKey == "albumname" {
                fill(&result.album, with: value)
            } else if commonKey == "artwork", let url = URL(string: value), url.scheme != nil {
                if result.coverURL == nil { result.coverURL = url }
            }
        }

        return result
    }

    private static func fillTitleAndArtist(_ value: String, into result: inout NowPlaying) {
        let parts = value.components(separatedBy: " - ")
        if parts.count > 1 {
            fill(&result.artist, with: parts[0])
            fill(&result.title, with: parts.dropFirst().joined(separator: " - "))
        } else {
            fill(&result.title, with: value)
        }
    }

    private static func fill(_ field: inout String?, with value: String) {
        guard field == nil, let value = nonblankString(value) else { return }
        field = value
    }

    private static func nonblankString(_ value: Any?) -> String? {
        guard let value = value as? String else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func description(of item: AVMetadataItem) -> String? {
        if let key = nonblankString(item.key), key.caseInsensitiveCompare("cover") == .orderedSame || key.caseInsensitiveCompare("palazzo_playback_id") == .orderedSame {
            return key.lowercased()
        }
        let attributes = item.extraAttributes ?? [:]
        for key in ["info", "description", "key"].map(AVMetadataExtraAttributeKey.init(rawValue:)) {
            if let value = nonblankString(attributes[key]), value.caseInsensitiveCompare("cover") == .orderedSame || value.caseInsensitiveCompare("palazzo_playback_id") == .orderedSame {
                return value.lowercased()
            }
        }
        return nil
    }
}
