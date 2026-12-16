import Foundation

nonisolated enum NowPlayingKind: String, Decodable, Equatable, Sendable {
    case song
    case spot
    case filler
    case live
    case idle
}

nonisolated struct NowPlayingStation: Decodable, Equatable, Sendable {
    let name: String?
}

/// v1 now-playing document. Unknown fields are ignored by the synthesized decoder.
nonisolated struct NowPlayingDocument: Decodable, Equatable, Sendable {
    let version: Int
    let station: NowPlayingStation
    let kind: NowPlayingKind
    let title: String?
    let artist: String?
    let album: String?
    let coverUrl: String?
    let startedAt: String?
    let durationSeconds: Double?
    let playbackId: String?
}

nonisolated struct NowPlayingMetadata: Equatable, Sendable {
    let album: String?
    let coverUrl: String?
}

extension NowPlayingDocument {
    /// The document base is the nowPlayingUrl with its last path component removed.
    static func base(for nowPlayingURL: URL) -> URL {
        nowPlayingURL.deletingLastPathComponent()
    }

    /// `<base>/now-playing/events`
    static func eventsURL(base: URL) -> URL {
        base.appendingPathComponent("now-playing").appendingPathComponent("events")
    }

    /// The document wins for album and cover when it provides them; the stream values fill the gaps.
    static func merge(
        document: NowPlayingDocument?,
        streamAlbum: String?,
        streamCover: String?
    ) -> NowPlayingMetadata {
        NowPlayingMetadata(
            album: document?.album ?? streamAlbum,
            coverUrl: document?.coverUrl ?? streamCover
        )
    }

    static func fetch(
        from url: URL,
        client: any NowPlayingHTTPClient = URLSessionNowPlayingHTTPClient()
    ) async throws -> NowPlayingDocument {
        let (data, response) = try await client.data(from: url)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw URLError(.badServerResponse)
        }
        return try JSONDecoder().decode(NowPlayingDocument.self, from: data)
    }
}
