import Foundation

nonisolated protocol NowPlayingHTTPClient: Sendable {
    func data(for request: URLRequest) async throws -> (Data, URLResponse)
}

nonisolated struct URLSessionNowPlayingHTTPClient: NowPlayingHTTPClient {
    let session: URLSession

    init(session: URLSession = .shared) {
        self.session = session
    }

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        try await session.data(for: request)
    }
}

/// Fetches the Palazzo now-playing document of a channel's `nowPlayingUrl`.
nonisolated struct NowPlayingClient: Sendable {
    private let transport: any NowPlayingHTTPClient

    init(transport: any NowPlayingHTTPClient = URLSessionNowPlayingHTTPClient()) {
        self.transport = transport
    }

    /// Sends no request without a URL. The stream's own metadata is enough to play, so a failed
    /// request, a non-2xx status, an undecodable body or another schema version yields nil.
    func document(at url: URL?) async -> NowPlayingDocument? {
        guard let url else { return nil }
        // The document changes with every song: a cached copy would describe the previous one.
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        guard let (data, response) = try? await transport.data(for: request),
              let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
              let document = try? JSONDecoder().decode(NowPlayingDocument.self, from: data),
              document.version == NowPlayingDocument.supportedVersion else {
            return nil
        }
        return document
    }
}
