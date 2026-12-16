import Foundation
import MediaPlayer
#if canImport(UIKit)
import UIKit
#endif

/// Where the now-playing info goes. The app uses MPNowPlayingInfoCenter; tests record.
@MainActor
protocol NowPlayingInfoSink: AnyObject {
    func setNowPlayingInfo(_ info: [String: Any]?)
}

/// The part of MPNowPlayingInfoCenter the sink writes, so tests can hand it a fake center.
protocol NowPlayingInfoCenter: AnyObject {
    var nowPlayingInfo: [String: Any]? { get set }
}

extension MPNowPlayingInfoCenter: NowPlayingInfoCenter {}

@MainActor
final class MPNowPlayingInfoCenterSink: NowPlayingInfoSink {
    private let center: any NowPlayingInfoCenter

    /// Writes to `MPNowPlayingInfoCenter.default()` unless another center is given.
    init(center: (any NowPlayingInfoCenter)? = nil) {
        self.center = center ?? MPNowPlayingInfoCenter.default()
    }

    func setNowPlayingInfo(_ info: [String: Any]?) {
        center.nowPlayingInfo = info
    }
}

/// Downloads cover art. The app uses HTTP; tests supply a fake.
nonisolated protocol NowPlayingArtworkFetching: Sendable {
    func imageData(for url: URL) async throws -> Data
}

nonisolated struct HTTPNowPlayingArtworkFetcher: NowPlayingArtworkFetching {
    private let client: any NowPlayingHTTPClient

    init(client: any NowPlayingHTTPClient = URLSessionNowPlayingHTTPClient()) {
        self.client = client
    }

    func imageData(for url: URL) async throws -> Data {
        let (data, response) = try await client.data(for: URLRequest(url: url, timeoutInterval: 10))
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw URLError(.badServerResponse)
        }
        return data
    }
}

/// Builds the MediaPlayer artwork value from downloaded bytes. MPMediaItemArtwork exists only on
/// UIKit platforms, so elsewhere there is no artwork.
nonisolated func defaultNowPlayingArtwork(from data: Data) -> Any? {
    #if canImport(UIKit)
    guard let image = UIImage(data: data) else { return nil }
    // MediaPlayer calls the handler off the main thread, so it must not be main-actor isolated.
    return MPMediaItemArtwork(boundsSize: image.size) { @Sendable _ in image }
    #else
    return nil
    #endif
}

/// Publishes the current song to MPNowPlayingInfoCenter. Cover art is fetched once per URL and
/// kept in a small cache; `clear()` removes the info when playback stops.
@MainActor
final class NowPlayingInfoPublisher {
    private let sink: any NowPlayingInfoSink
    private let fetcher: any NowPlayingArtworkFetching
    private let makeArtwork: (Data) -> Any?
    private let artworkCacheLimit: Int

    private var current: NowPlaying?
    private var generation = 0
    private var artworkTasks: [URL: Task<Data?, Never>] = [:]
    private var artworkOrder: [URL] = []

    init(
        sink: (any NowPlayingInfoSink)? = nil,
        fetcher: any NowPlayingArtworkFetching = HTTPNowPlayingArtworkFetcher(),
        makeArtwork: @escaping (Data) -> Any? = defaultNowPlayingArtwork,
        artworkCacheLimit: Int = 16
    ) {
        // Built here, not as a default argument: the app compiles this in Swift 5 mode, where a
        // default argument cannot call a main-actor initializer.
        self.sink = sink ?? MPNowPlayingInfoCenterSink()
        self.fetcher = fetcher
        self.makeArtwork = makeArtwork
        self.artworkCacheLimit = artworkCacheLimit
    }

    /// Publishes `nowPlaying` when it differs from what is published. Cover art is added when it
    /// arrives, and only if the song has not changed in the meantime.
    func publish(_ nowPlaying: NowPlaying) {
        guard nowPlaying != current else { return }
        current = nowPlaying
        generation += 1
        let generation = generation
        sink.setNowPlayingInfo(Self.info(for: nowPlaying, artwork: nil))

        guard let coverURL = nowPlaying.coverURL else { return }
        Task {
            guard let data = await artworkData(for: coverURL),
                  self.generation == generation,
                  self.current == nowPlaying,
                  let artwork = makeArtwork(data) else { return }
            sink.setNowPlayingInfo(Self.info(for: nowPlaying, artwork: artwork))
        }
    }

    /// Removes the published info and forgets the current song.
    func clear() {
        current = nil
        generation += 1
        sink.setNowPlayingInfo(nil)
    }

    /// The MediaPlayer keys for a live stream. Artwork is included only when it was built.
    static func info(for nowPlaying: NowPlaying, artwork: Any?) -> [String: Any] {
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

    /// One download per URL. A download that is already running is shared, and a failed one is
    /// forgotten so that a later song with the same cover tries again.
    private func artworkData(for url: URL) async -> Data? {
        if let task = artworkTasks[url] {
            return await task.value
        }
        let fetcher = fetcher
        let task = Task<Data?, Never> { try? await fetcher.imageData(for: url) }
        artworkTasks[url] = task
        artworkOrder.append(url)
        while artworkOrder.count > artworkCacheLimit {
            let evicted = artworkOrder.removeFirst()
            artworkTasks[evicted] = nil
        }
        let data = await task.value
        if data == nil, artworkTasks[url] == task {
            artworkTasks[url] = nil
            artworkOrder.removeAll { $0 == url }
        }
        return data
    }
}
