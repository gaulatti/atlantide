import Foundation

/// The Mattone now-playing JSON, schema v1. Unknown fields are ignored and nulls decode as nil.
struct NowPlayingDocument: Decodable, Equatable {
    let title: String?
    let artist: String?
    let album: String?
    let cover: String?

    static func decode(_ data: Data) throws -> NowPlayingDocument {
        try JSONDecoder().decode(NowPlayingDocument.self, from: data)
    }
}

/// The metadata shown for the playing channel. Stream-carried fields are merged in before the document.
struct NowPlayingSnapshot: Equatable {
    var title: String?
    var artist: String?
    var album: String?
    var cover: String?
}

enum NowPlayingMerge {
    /// The document wins for album and cover. Title and artist come from the stream first, then the document.
    static func merge(stream: NowPlayingSnapshot?, document: NowPlayingDocument?) -> NowPlayingSnapshot {
        NowPlayingSnapshot(
            title: stream?.title ?? document?.title,
            artist: stream?.artist ?? document?.artist,
            album: document?.album ?? stream?.album,
            cover: document?.cover ?? stream?.cover
        )
    }
}

enum NowPlayingEndpoints {
    static let eventName = "now-playing"

    /// `<base>/now-playing/events`, where `base` is the directory that holds the now-playing document.
    static func eventsURL(documentURL: URL) -> URL? {
        guard var components = URLComponents(url: documentURL, resolvingAgainstBaseURL: true) else { return nil }
        components.query = nil
        components.fragment = nil
        guard let stripped = components.url else { return nil }
        return URL(string: "now-playing/events", relativeTo: stripped.deletingLastPathComponent())?.absoluteURL
    }
}

struct ServerSentEvent: Equatable {
    let name: String
    let data: String
}

/// Splits a byte stream into SSE lines and dispatches events on blank lines.
/// Blank lines are kept as the dispatch signal. CRLF is treated as LF, and comment lines are ignored.
struct ServerSentEventParser {
    private var line: [UInt8] = []
    private var eventName: String?
    private var dataLines: [String] = []

    /// Feeds one byte and returns any events completed by it.
    mutating func append(_ byte: UInt8) -> [ServerSentEvent] {
        guard byte == 0x0A else {
            line.append(byte)
            return []
        }
        if line.last == 0x0D {
            line.removeLast()
        }
        let text = String(decoding: line, as: UTF8.self)
        line.removeAll(keepingCapacity: true)
        return consume(line: text)
    }

    private mutating func consume(line text: String) -> [ServerSentEvent] {
        if text.isEmpty {
            defer {
                eventName = nil
                dataLines = []
            }
            guard !dataLines.isEmpty else { return [] }
            return [ServerSentEvent(name: eventName ?? "message", data: dataLines.joined(separator: "\n"))]
        }
        if text.hasPrefix(":") {
            return []
        }
        let field: Substring
        var value: Substring
        if let colon = text.firstIndex(of: ":") {
            field = text[..<colon]
            value = text[text.index(after: colon)...]
            if value.first == " " {
                value = value.dropFirst()
            }
        } else {
            field = text[...]
            value = ""
        }
        switch field {
        case "event": eventName = String(value)
        case "data": dataLines.append(String(value))
        default: break
        }
        return []
    }
}
