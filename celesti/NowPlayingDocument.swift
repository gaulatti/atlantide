import Foundation
import OSLog

private let nowPlayingLog = Logger(subsystem: "com.gaulatti.celesti", category: "NowPlaying")

/// Palazzo's now-playing v1 document, the pinned contract of gaulatti/atlantide#45. Readers tolerate nulls
/// and wrongly typed fields (they read as absent), ignore unknown fields, and refuse any other version.
nonisolated struct NowPlayingDocument: Equatable, Sendable {
    let kind: String?
    let title: String?
    let artist: String?
    let album: String?
    let coverURL: URL?
    let playbackID: String?

    static func decode(_ data: Data) throws -> NowPlayingDocument {
        try JSONDecoder().decode(NowPlayingDocument.self, from: data)
    }
}

extension NowPlayingDocument: Decodable {
    private enum CodingKeys: String, CodingKey {
        case version, kind, title, artist, album, coverUrl, playbackId
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        guard try container.decode(Int.self, forKey: .version) == 1 else {
            throw DecodingError.dataCorruptedError(
                forKey: .version,
                in: container,
                debugDescription: "unsupported now-playing document version"
            )
        }
        kind = try? container.decodeIfPresent(String.self, forKey: .kind)
        title = try? container.decodeIfPresent(String.self, forKey: .title)
        artist = try? container.decodeIfPresent(String.self, forKey: .artist)
        album = try? container.decodeIfPresent(String.self, forKey: .album)
        coverURL = NowPlayingURL.httpURL(try? container.decodeIfPresent(String.self, forKey: .coverUrl))
        playbackID = try? container.decodeIfPresent(String.self, forKey: .playbackId)
    }
}

/// What the Apple TV knows about the playing item. The stream wins for title and artist; the now-playing
/// document wins for the cover and album (see `NowPlayingMerge`).
nonisolated struct NowPlayingDetails: Equatable, Sendable {
    var title: String?
    var artist: String?
    var album: String?
    var coverURL: URL?
    var playbackID: String?

    static let empty = NowPlayingDetails(title: nil, artist: nil, album: nil, coverURL: nil, playbackID: nil)
}

nonisolated enum NowPlayingMerge {
    /// Lays the document over the stream metadata. The JSON wins for cover and album wherever it has a value;
    /// the stream wins for title, artist and playback ID. Either source may be missing, so each field falls back
    /// to the other source's value.
    static func merge(stream: NowPlayingDetails, document: NowPlayingDocument) -> NowPlayingDetails {
        NowPlayingDetails(
            title: stream.title ?? document.title,
            artist: stream.artist ?? document.artist,
            album: document.album ?? stream.album,
            coverURL: document.coverURL ?? stream.coverURL,
            playbackID: stream.playbackID ?? document.playbackID
        )
    }
}

nonisolated enum NowPlayingURL {
    /// An absolute HTTP(S) URL, or nil for anything else.
    static func httpURL(_ raw: String?) -> URL? {
        guard let raw, let url = URL(string: raw), let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme) else { return nil }
        return url
    }
}

/// Reads Server-Sent Events one line at a time. A blank line ends an event; only `now-playing` events carry a
/// document, and any other event, comment or field is skipped.
nonisolated struct NowPlayingEventParser {
    private var eventName: String?
    private var dataLines: [String] = []

    /// The decoded document when a `now-playing` event completes, or its decoding error when the event is malformed.
    mutating func consume(_ line: String) -> Result<NowPlayingDocument, Error>? {
        if line.isEmpty {
            defer {
                eventName = nil
                dataLines.removeAll()
            }
            guard eventName == "now-playing", !dataLines.isEmpty else { return nil }
            return Result { try NowPlayingDocument.decode(Data(dataLines.joined(separator: "\n").utf8)) }
        }
        guard !line.hasPrefix(":") else { return nil }
        let field: Substring
        var value: Substring
        if let colon = line.firstIndex(of: ":") {
            field = line[..<colon]
            value = line[line.index(after: colon)...]
            if value.first == " " { value = value.dropFirst() }
        } else {
            field = Substring(line)
            value = ""
        }
        switch field {
        case "event": eventName = String(value)
        case "data": dataLines.append(String(value))
        default: break
        }
        return nil
    }
}

/// The network under the now-playing subscription, so the session can be tested without a server.
nonisolated protocol NowPlayingTransport: Sendable {
    /// The lines of the Server-Sent Events response. The stream throws when the connection fails or drops.
    func events(at url: URL) async throws -> AsyncThrowingStream<String, Error>
    /// The body of a now-playing JSON document.
    func document(at url: URL) async throws -> Data
}

nonisolated struct URLSessionNowPlayingTransport: NowPlayingTransport {
    let session: URLSession

    init(session: URLSession = .shared) {
        self.session = session
    }

    func events(at url: URL) async throws -> AsyncThrowingStream<String, Error> {
        var request = URLRequest(url: url)
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        let (bytes, response) = try await session.bytes(for: request)
        try Self.requireSuccess(response)
        return Self.relay(bytes.lines)
    }

    /// Forwards `lines` until they end, then ends with their error if they failed. Reading stops when the consumer goes away.
    /// The pump task takes `lines` straight from this function, not through a nested closure, so a non-Sendable
    /// sequence is handed over once under Swift 6 region checking.
    static func relay<Lines: AsyncSequence>(_ lines: sending Lines) -> AsyncThrowingStream<String, Error> where Lines.Element == String {
        let (stream, continuation) = AsyncThrowingStream<String, Error>.makeStream()
        let pump = Task {
            do {
                for try await line in lines {
                    continuation.yield(line)
                }
                continuation.finish()
            } catch {
                continuation.finish(throwing: error)
            }
        }
        continuation.onTermination = { _ in pump.cancel() }
        return stream
    }

    func document(at url: URL) async throws -> Data {
        let (data, response) = try await session.data(for: URLRequest(url: url))
        try Self.requireSuccess(response)
        return data
    }

    private static func requireSuccess(_ response: URLResponse) throws {
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw URLError(.badServerResponse)
        }
    }
}

/// One playback's now-playing subscription. It listens to the event stream beside the document. When the stream
/// fails or ends, it polls the document every `pollInterval`, but only while the channel is playing.
@MainActor
final class NowPlayingDocumentSession {
    private let documentURL: URL
    private let eventsURL: URL
    private let transport: any NowPlayingTransport
    private let pollInterval: Duration
    private let pause: @Sendable (Duration) async throws -> Void
    private let onDocument: @MainActor (NowPlayingDocument) -> Void
    private var playing = false
    private var subscription: Task<Void, Never>?
    private var polling: Task<Void, Never>?

    /// `<base>/now-playing/events` sits beside the document, so `<base>` is the directory of `documentURL`.
    init(
        documentURL: URL,
        transport: any NowPlayingTransport,
        pollInterval: Duration,
        pause: @escaping @Sendable (Duration) async throws -> Void,
        onDocument: @escaping @MainActor (NowPlayingDocument) -> Void
    ) {
        self.documentURL = documentURL
        self.eventsURL = documentURL.deletingLastPathComponent().appendingPathComponent("now-playing/events")
        self.transport = transport
        self.pollInterval = pollInterval
        self.pause = pause
        self.onDocument = onDocument
    }

    func start() {
        guard subscription == nil, polling == nil else { return }
        subscription = Task { await self.subscribe() }
    }

    func setPlaying(_ playing: Bool) {
        self.playing = playing
    }

    func stop() {
        subscription?.cancel()
        polling?.cancel()
        subscription = nil
        polling = nil
    }

    private func subscribe() async {
        do {
            let lines = try await transport.events(at: eventsURL)
            var parser = NowPlayingEventParser()
            for try await line in lines {
                deliver(parser.consume(line))
            }
        } catch {
            nowPlayingLog.error("now-playing events failed: \(error.localizedDescription, privacy: .public)")
        }
        guard !Task.isCancelled else { return }
        startPolling()
    }

    private func deliver(_ result: Result<NowPlayingDocument, Error>?) {
        guard !Task.isCancelled else { return }
        switch result {
        case .success(let document)?: onDocument(document)
        case .failure(let error)?: nowPlayingLog.error("now-playing event rejected: \(error.localizedDescription, privacy: .public)")
        case nil: break
        }
    }

    private func startPolling() {
        guard polling == nil else { return }
        polling = Task { await self.poll() }
    }

    private func poll() async {
        while !Task.isCancelled {
            if playing { await fetchDocument() }
            do {
                try await pause(pollInterval)
            } catch {
                return
            }
        }
    }

    private func fetchDocument() async {
        do {
            let data = try await transport.document(at: documentURL)
            let document = try NowPlayingDocument.decode(data)
            guard !Task.isCancelled else { return }
            onDocument(document)
        } catch {
            guard !Task.isCancelled else { return }
            nowPlayingLog.error("now-playing poll failed: \(error.localizedDescription, privacy: .public)")
        }
    }
}
