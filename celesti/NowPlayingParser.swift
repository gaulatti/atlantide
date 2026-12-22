import AVFoundation
import Foundation

enum NowPlayingParser {
    static func parse(_ items: [AVMetadataItem]) -> NowPlaying? {
        var result = NowPlaying()
        for item in items {
            guard let value = nonblank(item.value as? String) else { continue }
            let identifier = item.identifier?.rawValue.lowercased() ?? ""
            let common = item.commonKey?.rawValue.lowercased() ?? ""
            let keyText = item.key as? String
            let description = (keyText.flatMap { ["wxxx", "txxx"].contains($0.lowercased()) ? nil : $0 })
                ?? (item.extraAttributes?[AVMetadataExtraAttributeKey.info] as? String)
            if identifier == "id3/wxxx" || identifier.hasSuffix("/wxxx") {
                if description?.lowercased() == "cover", result.coverURL == nil, let url = URL(string: value), ["http", "https"].contains(url.scheme?.lowercased() ?? "") { result.coverURL = url }
            } else if identifier == "id3/txxx" || identifier.hasSuffix("/txxx") {
                if description == "palazzo_playback_id", result.playbackId == nil { result.playbackId = value }
            } else if identifier == "id3/tit2" || identifier.hasSuffix("/tit2") {
                if result.title == nil { result.title = value }
            } else if identifier == "id3/tpe1" || identifier.hasSuffix("/tpe1") {
                if result.artist == nil { result.artist = value }
            } else if identifier == "id3/talb" || identifier.hasSuffix("/talb") {
                if result.album == nil { result.album = value }
            } else if identifier == "icy/streamtitle" || common == "title" {
                if result.title == nil || result.artist == nil {
                    let split = value.range(of: " - ")
                    if let split {
                        if result.artist == nil { result.artist = nonblank(String(value[..<split.lowerBound])) }
                        if result.title == nil { result.title = nonblank(String(value[split.upperBound...])) }
                    } else if result.title == nil { result.title = value }
                }
            } else if common == "artist", result.artist == nil { result.artist = value }
            else if common == "albumname", result.album == nil { result.album = value }
            else if common == "artwork", result.coverURL == nil, let url = URL(string: value), ["http", "https"].contains(url.scheme?.lowercased() ?? "") { result.coverURL = url }
        }
        return [result.title, result.artist, result.album, result.coverURL?.absoluteString, result.playbackId].contains(where: { $0 != nil }) ? result : nil
    }

    static func nonblank(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
