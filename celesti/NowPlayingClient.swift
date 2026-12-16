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

/// Fetches the Palazzo now-playing document for a channel's `nowPlayingUrl`.
nonisolated struct NowPlayingClient: Sendable {
    private let client: any NowPlayingHTTPClient

    init(client: any NowPlayingHTTPClient = URLSessionNowPlayingHTTPClient()) {
        self.client = client
    }

    /// Returns nil, and sends no request, when the channel has no `nowPlayingUrl`.
    /// Throws on a transport failure or a non-2xx status.
    func document(at url: URL?) async throws -> NowPlayingDocument? {
        guard let url else { return nil }
        var request = URLRequest(url: url, timeoutInterval: 10)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await client.data(for: request)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw URLError(.badServerResponse)
        }
        return try JSONDecoder().decode(NowPlayingDocument.self, from: data)
    }
}
