import Foundation
import MediaPlayer
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// Receives the system now-playing dictionary. Production wraps MPNowPlayingInfoCenter.
@MainActor
protocol NowPlayingInfoSink: AnyObject {
    func setNowPlayingInfo(_ info: [String: Any])
    func clearNowPlayingInfo()
}

/// Loads the bytes of a cover image. Production uses URLSession.
nonisolated protocol NowPlayingArtworkLoader: Sendable {
    func loadArtwork(from url: URL) async -> Data?
}

nonisolated struct URLSessionNowPlayingArtworkLoader: NowPlayingArtworkLoader {
    let session: URLSession

    init(session: URLSession = .shared) {
        self.session = session
    }

    func loadArtwork(from url: URL) async -> Data? {
        guard let result = try? await session.data(from: url) else { return nil }
        if let http = result.1 as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            return nil
        }
        return result.0
    }
}

/// Production sink: the system now-playing centre.
@MainActor
final class MediaPlayerNowPlayingInfoSink: NowPlayingInfoSink {
    func setNowPlayingInfo(_ info: [String: Any]) {
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    func clearNowPlayingInfo() {
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }
}

/// Publishes the playing stream to MPNowPlayingInfoCenter (through the injected sink).
///
/// Text is published at once, with the cover when it is already cached; otherwise the cover follows
/// when it arrives. The most recent covers are kept until `clear()`; a failed fetch is not kept, so
/// the next publish retries it.
@MainActor
final class NowPlayingInfoPublisher {
    static let artworkCacheLimit = 8

    private let sink: any NowPlayingInfoSink
    private let artwork: any NowPlayingArtworkLoader
    private var cache: [URL: MPMediaItemArtwork] = [:]
    /// Cached URLs, least recently used first.
    private var cacheOrder: [URL] = []
    private var fetches: [URL: Task<Data?, Never>] = [:]
    /// Advanced by every publish and clear, so a slow artwork fetch cannot overwrite a newer state.
    private var generation = 0

    init(sink: any NowPlayingInfoSink, artwork: any NowPlayingArtworkLoader) {
        self.sink = sink
        self.artwork = artwork
    }

    /// Sets the info before returning, so a later `clear()` is never undone. The returned task, if
    /// any, adds the cover once it has been fetched.
    @discardableResult
    func publish(_ nowPlaying: NowPlaying) -> Task<Void, Never>? {
        generation += 1
        let current = generation
        let url = nowPlaying.coverURL
        let cached = url.flatMap { cachedArtwork(for: $0) }
        sink.setNowPlayingInfo(Self.info(for: nowPlaying, artwork: cached))
        guard let url, cached == nil else { return nil }

        let fetch = fetches[url] ?? {
            let loader = artwork
            let task = Task { await loader.loadArtwork(from: url) }
            fetches[url] = task
            return task
        }()
        return Task {
            let data = await fetch.value
            // A clear() or a newer fetch of the same URL owns the entry now.
            if fetches[url] == fetch {
                fetches[url] = nil
                if let data, let image = Self.makeArtwork(from: data) {
                    store(image, for: url)
                }
            }
            guard current == generation, let image = cache[url] else { return }
            sink.setNowPlayingInfo(Self.info(for: nowPlaying, artwork: image))
        }
    }

    func clear() {
        generation += 1
        fetches = [:]
        cache = [:]
        cacheOrder = []
        sink.clearNowPlayingInfo()
    }

    private func cachedArtwork(for url: URL) -> MPMediaItemArtwork? {
        guard let image = cache[url] else { return nil }
        cacheOrder.removeAll { $0 == url }
        cacheOrder.append(url)
        return image
    }

    private func store(_ image: MPMediaItemArtwork, for url: URL) {
        cache[url] = image
        cacheOrder.removeAll { $0 == url }
        cacheOrder.append(url)
        if cacheOrder.count > Self.artworkCacheLimit {
            cache[cacheOrder.removeFirst()] = nil
        }
    }

    /// The system dictionary for a live stream. Absent fields are left out.
    static func info(for nowPlaying: NowPlaying, artwork: MPMediaItemArtwork?) -> [String: Any] {
        var info: [String: Any] = [MPNowPlayingInfoPropertyIsLiveStream: true]
        if let title = nowPlaying.title {
            info[MPMediaItemPropertyTitle] = title
        }
        if let artist = nowPlaying.artist {
            info[MPMediaItemPropertyArtist] = artist
        }
        if let album = nowPlaying.album {
            info[MPMediaItemPropertyAlbumTitle] = album
        }
        if let artwork {
            info[MPMediaItemPropertyArtwork] = artwork
        }
        return info
    }

    /// Nonisolated: the system calls the request handler off the main thread.
    nonisolated private static func makeArtwork(from data: Data) -> MPMediaItemArtwork? {
        #if canImport(UIKit)
        guard let image = UIImage(data: data) else { return nil }
        return MPMediaItemArtwork(boundsSize: image.size, requestHandler: { _ in image })
        #elseif canImport(AppKit)
        guard let image = NSImage(data: data) else { return nil }
        return MPMediaItemArtwork(boundsSize: image.size, requestHandler: { _ in image })
        #else
        return nil
        #endif
    }
}
