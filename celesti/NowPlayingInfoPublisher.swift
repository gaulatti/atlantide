import Foundation
import MediaPlayer
#if canImport(UIKit)
import UIKit
private typealias CoverImage = UIImage
#else
import AppKit
private typealias CoverImage = NSImage
#endif

/// Where the now-playing info goes: `MPNowPlayingInfoCenter` in the app, a recorder in unit tests.
@MainActor
protocol NowPlayingInfoSink: AnyObject {
    var nowPlayingInfo: [String: Any]? { get set }
}

extension MPNowPlayingInfoCenter: NowPlayingInfoSink {}

/// Publishes the playing song to `MPNowPlayingInfoCenter`, so Control Center shows it (gaulatti/atlantide#45).
/// The artwork is fetched once per URL and cached; a cover that arrives after the song has changed is dropped.
@MainActor
final class NowPlayingInfoPublisher {
    private let center: any NowPlayingInfoSink
    private let artwork: NowPlayingArtworkCache
    private var coverShown: URL?
    /// The latest cover fetch, so a caller can wait for it.
    private(set) var coverTask: Task<Void, Never>?

    init(center: any NowPlayingInfoSink, artwork: NowPlayingArtworkCache) {
        self.center = center
        self.artwork = artwork
    }

    func publish(_ song: NowPlaying) {
        guard !song.isEmpty else {
            clear()
            return
        }
        var info: [String: Any] = [MPNowPlayingInfoPropertyIsLiveStream: true]
        if let title = song.title { info[MPMediaItemPropertyTitle] = title }
        if let artist = song.artist { info[MPMediaItemPropertyArtist] = artist }
        if let album = song.album { info[MPMediaItemPropertyAlbumTitle] = album }
        center.nowPlayingInfo = info

        coverShown = song.coverURL
        guard let coverURL = song.coverURL else { return }
        coverTask = Task { @MainActor in
            guard let data = await self.artwork.artwork(for: coverURL),
                  let image = CoverImage(data: data),
                  self.coverShown == coverURL else { return }
            var updated = self.center.nowPlayingInfo ?? [:]
            updated[MPMediaItemPropertyArtwork] = Self.mediaArtwork(image)
            self.center.nowPlayingInfo = updated
        }
    }

    /// MediaPlayer calls the request handler off the main thread, so the handler must not inherit main-actor isolation.
    nonisolated private static func mediaArtwork(_ image: CoverImage) -> MPMediaItemArtwork {
        MPMediaItemArtwork(boundsSize: image.size) { _ in image }
    }

    func clear() {
        coverShown = nil
        center.nowPlayingInfo = nil
    }
}
