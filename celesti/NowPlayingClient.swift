import Foundation

protocol NowPlayingHTTPTransport: Sendable {
    func data(from url: URL) async throws -> (Data, URLResponse)
}

struct URLSessionNowPlayingTransport: NowPlayingHTTPTransport {
    var session: URLSession = .shared
    func data(from url: URL) async throws -> (Data, URLResponse) { try await session.data(from: url) }
}

struct NowPlayingClient {
    let transport: any NowPlayingHTTPTransport
    init(transport: any NowPlayingHTTPTransport = URLSessionNowPlayingTransport()) { self.transport = transport }

    func fetch(nowPlayingUrl: URL?) async throws -> NowPlayingDocument? {
        guard let nowPlayingUrl else { return nil }
        let (data, response) = try await transport.data(from: nowPlayingUrl)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else { throw URLError(.badServerResponse) }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let document = try decoder.decode(NowPlayingDocument.self, from: data)
        return document.version == 1 ? document : nil
    }
}
