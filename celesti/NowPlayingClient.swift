import Foundation

/// The HTTP seam for the now-playing document and cover artwork. Unit tests substitute a mock, so they
/// never touch the network.
nonisolated protocol NowPlayingHTTPClient: Sendable {
    func data(from url: URL) async throws -> Data
}

nonisolated struct URLSessionNowPlayingHTTPClient: NowPlayingHTTPClient {
    let session: URLSession

    init(session: URLSession = .shared) {
        self.session = session
    }

    func data(from url: URL) async throws -> Data {
        let (data, response) = try await session.data(from: url)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw URLError(.badServerResponse)
        }
        return data
    }
}

/// Reads a channel's optional now-playing document (gaulatti/atlantide#45).
nonisolated struct NowPlayingClient: Sendable {
    let http: any NowPlayingHTTPClient

    /// Loads the song from the channel's `nowPlayingUrl`. A channel without one (nil or blank) makes no
    /// request and uses in-stream metadata only. Any failure, an unsupported version or an empty
    /// document gives nil.
    func load(from nowPlayingURL: String?) async -> NowPlaying? {
        guard let text = NowPlaying.cleaned(nowPlayingURL), let url = URL(string: text) else {
            return nil
        }
        guard let data = try? await http.data(from: url) else { return nil }
        guard let document = try? JSONDecoder().decode(NowPlayingDocument.self, from: data),
              document.isSupported else {
            return nil
        }
        let song = document.nowPlaying
        return song.isEmpty ? nil : song
    }
}

/// Cover artwork, fetched once per URL and kept for the session. A failed fetch is not kept, so the
/// next request for that URL tries again.
actor NowPlayingArtworkCache {
    private let http: any NowPlayingHTTPClient
    private var images: [URL: Data] = [:]

    init(http: any NowPlayingHTTPClient) {
        self.http = http
    }

    func artwork(for url: URL) async -> Data? {
        if let cached = images[url] { return cached }
        guard let data = try? await http.data(from: url) else { return nil }
        images[url] = data
        return data
    }
}
