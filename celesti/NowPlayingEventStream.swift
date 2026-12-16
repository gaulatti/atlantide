import Foundation

/// Opens the now-playing Server-Sent Events stream and yields its raw bytes.
nonisolated protocol NowPlayingEventTransport: Sendable {
    func bytes(for url: URL) async throws -> AsyncThrowingStream<UInt8, any Error>
}

nonisolated struct URLSessionNowPlayingEventTransport: NowPlayingEventTransport {
    let session: URLSession

    init(session: URLSession = .shared) {
        self.session = session
    }

    func bytes(for url: URL) async throws -> AsyncThrowingStream<UInt8, any Error> {
        var request = URLRequest(url: url)
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        let (asyncBytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw URLError(.badServerResponse)
        }
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    for try await byte in asyncBytes {
                        continuation.yield(byte)
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

/// Splits a byte stream into lines: LF ends a line, one trailing CR is dropped, and empty lines are kept.
/// An unterminated final line is never emitted.
nonisolated struct ServerSentLineSplitter: Sendable {
    private var pending: [UInt8] = []

    /// Consumes one byte and returns the completed line when the byte is LF.
    mutating func append(_ byte: UInt8) -> String? {
        guard byte == 0x0A else {
            pending.append(byte)
            return nil
        }
        if pending.last == 0x0D {
            pending.removeLast()
        }
        defer { pending.removeAll(keepingCapacity: true) }
        return String(decoding: pending, as: UTF8.self)
    }

    /// Splits a complete buffer into its lines.
    static func lines(in bytes: [UInt8]) -> [String] {
        var splitter = ServerSentLineSplitter()
        return bytes.compactMap { splitter.append($0) }
    }
}

/// Accumulates SSE fields and dispatches a `now-playing` event on each blank line.
/// Comment lines and other event names are ignored; the event state resets after every blank line.
nonisolated struct NowPlayingEventDispatcher: Sendable {
    static let eventName = "now-playing"

    private var eventType: String?
    private var dataLines: [String] = []

    /// Consumes one line. A blank line returns the dispatched event's data as UTF-8 JSON, if it is a now-playing event.
    mutating func consume(_ line: String) -> Data? {
        if line.isEmpty {
            defer {
                eventType = nil
                dataLines.removeAll()
            }
            guard eventType == Self.eventName, !dataLines.isEmpty else { return nil }
            return Data(dataLines.joined(separator: "\n").utf8)
        }
        if line.hasPrefix(":") { return nil }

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
        case "event": eventType = String(value)
        case "data": dataLines.append(String(value))
        default: break
        }
        return nil
    }
}

/// The now-playing payloads of an open event stream, one per dispatched event.
nonisolated struct NowPlayingPayloadSequence: AsyncSequence, Sendable {
    typealias Element = Data

    let bytes: AsyncThrowingStream<UInt8, any Error>

    struct AsyncIterator: AsyncIteratorProtocol {
        var bytes: AsyncThrowingStream<UInt8, any Error>.AsyncIterator
        var splitter = ServerSentLineSplitter()
        var dispatcher = NowPlayingEventDispatcher()

        mutating func next() async throws -> Data? {
            while let byte = try await bytes.next() {
                guard let line = splitter.append(byte) else { continue }
                if let payload = dispatcher.consume(line) {
                    return payload
                }
            }
            return nil
        }
    }

    func makeAsyncIterator() -> AsyncIterator {
        AsyncIterator(bytes: bytes.makeAsyncIterator())
    }
}

nonisolated enum NowPlayingEventStream {
    /// Opens the subscription at `eventsURL` and returns its now-playing payloads.
    static func payloads(
        eventsURL: URL,
        transport: any NowPlayingEventTransport
    ) async throws -> NowPlayingPayloadSequence {
        NowPlayingPayloadSequence(bytes: try await transport.bytes(for: eventsURL))
    }
}
