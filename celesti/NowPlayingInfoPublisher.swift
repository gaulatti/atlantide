import Foundation
import MediaPlayer
#if canImport(UIKit)
import UIKit
#endif

@MainActor
protocol NowPlayingInfoSink {
    func set(_ information: [String: Any])
    func clear()
}

protocol NowPlayingArtworkLoader: Sendable {
    func load(_ url: URL) async throws -> Data
}

struct URLSessionNowPlayingArtworkLoader: NowPlayingArtworkLoader {
    func load(_ url: URL) async throws -> Data { try await URLSession.shared.data(from: url).0 }
}

@MainActor
struct MPNowPlayingInfoSink: NowPlayingInfoSink {
    func set(_ information: [String: Any]) { MPNowPlayingInfoCenter.default().nowPlayingInfo = information }
    func clear() { MPNowPlayingInfoCenter.default().nowPlayingInfo = nil }
}

@MainActor
final class NowPlayingInfoPublisher {
    private let sink: any NowPlayingInfoSink
    private let artworkLoader: any NowPlayingArtworkLoader
    private var artworkCache: [URL: Data] = [:]
    /// The defaults are made inside the initializer: a default argument is evaluated outside the main actor.
    init(sink: (any NowPlayingInfoSink)? = nil, artworkLoader: (any NowPlayingArtworkLoader)? = nil) {
        self.sink = sink ?? MPNowPlayingInfoSink()
        self.artworkLoader = artworkLoader ?? URLSessionNowPlayingArtworkLoader()
    }

    func publish(_ value: NowPlaying?) async {
        guard let value else { clear(); return }
        var info: [String: Any] = [MPNowPlayingInfoPropertyIsLiveStream: true]
        if let title = value.title { info[MPMediaItemPropertyTitle] = title }
        if let artist = value.artist { info[MPMediaItemPropertyArtist] = artist }
        if let album = value.album { info[MPMediaItemPropertyAlbumTitle] = album }
        if let url = value.coverURL {
            do {
                let data: Data
                if let cached = artworkCache[url] { data = cached }
                else { data = try await artworkLoader.load(url); artworkCache[url] = data }
                #if canImport(UIKit)
                if let image = UIImage(data: data) {
                    info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
                }
                #endif
            } catch { /* Metadata remains useful when artwork is temporarily unavailable. */ }
        }
        sink.set(info)
    }

    func clear() { sink.clear() }
}
