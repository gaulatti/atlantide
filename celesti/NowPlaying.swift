import Foundation

/// What is playing now, as far as Celesti knows it.
nonisolated struct NowPlaying: Equatable, Sendable {
    var title: String?
    var artist: String?
    var album: String?
    var coverURL: URL?
    var playbackId: String?

    /// Merges the stream's own metadata with the Palazzo now-playing document.
    /// The stream keeps title, artist and playbackId when it has them; the document fills
    /// those gaps and wins album and cover.
    static func merge(stream: NowPlaying, document: NowPlayingDocument?) -> NowPlaying {
        guard let document else { return stream }
        return NowPlaying(
            title: stream.title ?? document.title,
            artist: stream.artist ?? document.artist,
            album: document.album ?? stream.album,
            coverURL: document.coverURL ?? stream.coverURL,
            playbackId: stream.playbackId ?? document.playbackId
        )
    }
}

/// Palazzo now-playing document, schema v1. Every field is optional; unknown keys are ignored,
/// and a field whose value has the wrong type is dropped rather than failing the whole document.
nonisolated struct NowPlayingDocument: Decodable, Equatable {
    let version: Int?
    let kind: NowPlayingKind?
    let title: String?
    let artist: String?
    let album: String?
    let coverURL: URL?
    let playbackId: String?

    private enum CodingKeys: String, CodingKey {
        case version, kind, title, artist, album, coverUrl, playbackId
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = try? container.decodeIfPresent(Int.self, forKey: .version)
        kind = try? container.decodeIfPresent(NowPlayingKind.self, forKey: .kind)
        title = nowPlayingText(try? container.decodeIfPresent(String.self, forKey: .title))
        artist = nowPlayingText(try? container.decodeIfPresent(String.self, forKey: .artist))
        album = nowPlayingText(try? container.decodeIfPresent(String.self, forKey: .album))
        coverURL = webURL(try? container.decodeIfPresent(String.self, forKey: .coverUrl))
        playbackId = nowPlayingText(try? container.decodeIfPresent(String.self, forKey: .playbackId))
    }

    init(
        version: Int? = nil,
        kind: NowPlayingKind? = nil,
        title: String? = nil,
        artist: String? = nil,
        album: String? = nil,
        coverURL: URL? = nil,
        playbackId: String? = nil
    ) {
        self.version = version
        self.kind = kind
        self.title = title
        self.artist = artist
        self.album = album
        self.coverURL = coverURL
        self.playbackId = playbackId
    }
}

/// The `kind` values of schema v1. A value outside this list decodes as nil.
nonisolated enum NowPlayingKind: String, Decodable, Equatable {
    case song
    case spot
    case filler
    case live
    case idle
}

/// Trims text and turns blank text into nil.
nonisolated func nowPlayingText(_ value: String?) -> String? {
    guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
        return nil
    }
    return trimmed
}

/// An http or https URL, or nil. Any other scheme is rejected.
nonisolated func webURL(_ value: String?) -> URL? {
    guard let text = nowPlayingText(value), let url = URL(string: text) else { return nil }
    guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else { return nil }
    return url
}

/// Answers with the channel's Palazzo now-playing URL, or nil when it has none. Asked only once
/// there is a song to look up, so finding the URL never delays playback.
typealias NowPlayingURLSource = @MainActor () async -> URL?

/// The now-playing state of one player: which playback the metadata belongs to, where the stream's
/// document comes from, and what is published to the system.
@MainActor
final class NowPlayingSession {
    /// Identifies one playback. Metadata and lookups of an ended or replaced playback are dropped.
    struct Playback: Equatable {
        fileprivate let generation: Int
    }

    private struct Stream {
        let url: URL
        let channelID: String?
        let documentURL: NowPlayingURLSource?
    }

    private let client: NowPlayingClient
    private let publisher: NowPlayingInfoPublisher
    private let reportFailure: (any Error) -> Void

    private var generation = 0
    /// Outlives `end()`, so that a restart or retry of the same stream finds its document again.
    private var stream: Stream?
    private var lastMetadata: NowPlayingParseResult?
    private var lookup: Task<Void, Never>?

    init(
        client: NowPlayingClient? = nil,
        publisher: NowPlayingInfoPublisher? = nil,
        reportFailure: @escaping (any Error) -> Void
    ) {
        self.client = client ?? NowPlayingClient()
        self.publisher = publisher ?? NowPlayingInfoPublisher()
        self.reportFailure = reportFailure
    }

    /// Starts a playback. Without a `documentURL`, the same stream on the same channel keeps the
    /// one it was started with.
    func begin(streamURL: URL, channelID: String?, documentURL: NowPlayingURLSource?) -> Playback {
        end()
        let kept = stream.flatMap { $0.url == streamURL && $0.channelID == channelID ? $0.documentURL : nil }
        stream = Stream(url: streamURL, channelID: channelID, documentURL: documentURL ?? kept)
        return Playback(generation: generation)
    }

    /// Playback stopped or failed: drops what is pending and clears the published info.
    func end() {
        generation += 1
        lookup?.cancel()
        lookup = nil
        lastMetadata = nil
        publisher.clear()
    }

    /// Stream metadata arrived for `playback`. Reports the stream title at once, then fetches the
    /// channel's document, publishes the merge and reports it. Repeats of the same metadata are
    /// ignored, so the document is fetched once per change.
    func receive(
        _ result: NowPlayingParseResult,
        for playback: Playback,
        onStreamTitle: (String?) -> Void,
        onSong: @escaping @MainActor (NowPlaying) -> Void
    ) {
        guard playback.generation == generation,
              result.hasSongMetadata,
              result != lastMetadata else { return }
        lastMetadata = result
        onStreamTitle(result.streamTitle)

        lookup?.cancel()
        let documentURL = stream?.documentURL
        let client = client
        lookup = Task { [weak self] in
            let url = await documentURL?()
            guard !Task.isCancelled else { return }
            var document: NowPlayingDocument?
            do {
                document = try await client.document(at: url)
            } catch {
                self?.reportFailure(error)
            }
            guard !Task.isCancelled, let self, playback.generation == self.generation else { return }
            let song = NowPlaying.merge(stream: result.nowPlaying, document: document)
            self.publisher.publish(song)
            onSong(song)
        }
    }
}
