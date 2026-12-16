import Foundation

nonisolated protocol NowPlayingByteTransport: Sendable {
    func bytes(for request: URLRequest) async throws -> AsyncThrowingStream<UInt8, Error>
}

/// The network calls now-playing makes, injectable so unit tests never build a URLSession.
nonisolated protocol NowPlayingHTTPClient: Sendable {
    func data(from url: URL) async throws -> (Data, URLResponse)
    func byteStream(for request: URLRequest) async throws -> (AsyncThrowingStream<UInt8, Error>, URLResponse)
}

nonisolated struct URLSessionNowPlayingHTTPClient: NowPlayingHTTPClient {
    let session: URLSession

    init(session: URLSession = .shared) {
        self.session = session
    }

    func data(from url: URL) async throws -> (Data, URLResponse) {
        try await session.data(from: url)
    }

    func byteStream(for request: URLRequest) async throws -> (AsyncThrowingStream<UInt8, Error>, URLResponse) {
        let (bytes, response) = try await session.bytes(for: request)
        return (URLSessionNowPlayingByteTransport.relay(bytes), response)
    }
}

nonisolated struct URLSessionNowPlayingByteTransport: NowPlayingByteTransport {
    let client: any NowPlayingHTTPClient

    init(client: any NowPlayingHTTPClient = URLSessionNowPlayingHTTPClient()) {
        self.client = client
    }

    func bytes(for request: URLRequest) async throws -> AsyncThrowingStream<UInt8, Error> {
        let (bytes, response) = try await client.byteStream(for: request)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw URLError(.badServerResponse)
        }
        return bytes
    }

    /// Forwards every byte of the source, then finishes, or throws the source's failure.
    static func relay<Source: AsyncSequence & Sendable>(
        _ source: Source
    ) -> AsyncThrowingStream<UInt8, Error> where Source.Element == UInt8 {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    for try await byte in source {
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

/// Pure SSE framing over raw bytes. Splits on LF, drops a trailing CR, keeps empty lines
/// (a blank line dispatches the event), and ignores comment lines.
nonisolated struct NowPlayingSSESplitter: Sendable {
    static let eventName = "now-playing"

    private var lineBytes: [UInt8] = []
    private var eventType: String?
    private var dataLines: [String] = []

    /// Feeds one byte. Returns the data payload when a blank line dispatches a now-playing event.
    mutating func consume(_ byte: UInt8) -> String? {
        guard byte == UInt8(ascii: "\n") else {
            lineBytes.append(byte)
            return nil
        }
        if lineBytes.last == UInt8(ascii: "\r") {
            lineBytes.removeLast()
        }
        let line = String(decoding: lineBytes, as: UTF8.self)
        lineBytes.removeAll(keepingCapacity: true)
        return process(line)
    }

    private mutating func process(_ line: String) -> String? {
        if line.isEmpty {
            return dispatch()
        }
        if line.hasPrefix(":") {
            return nil
        }
        let field: Substring
        var value: Substring
        if let colon = line.firstIndex(of: ":") {
            field = line[..<colon]
            value = line[line.index(after: colon)...]
            if value.first == " " {
                value = value.dropFirst()
            }
        } else {
            field = line[...]
            value = ""
        }
        switch field {
        case "event": eventType = String(value)
        case "data": dataLines.append(String(value))
        default: break
        }
        return nil
    }

    private mutating func dispatch() -> String? {
        defer {
            eventType = nil
            dataLines.removeAll()
        }
        guard eventType == Self.eventName, !dataLines.isEmpty else { return nil }
        return dataLines.joined(separator: "\n")
    }
}

nonisolated struct NowPlayingEventStream: Sendable {
    let transport: any NowPlayingByteTransport

    init(transport: any NowPlayingByteTransport = URLSessionNowPlayingByteTransport()) {
        self.transport = transport
    }

    /// Subscribes to the events URL and yields each decodable now-playing document.
    /// Malformed payloads are skipped. The stream finishes when the connection ends and throws on transport failure.
    func documents(eventsURL: URL) async throws -> AsyncThrowingStream<NowPlayingDocument, Error> {
        var request = URLRequest(url: eventsURL)
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        let bytes = try await transport.bytes(for: request)
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    var splitter = NowPlayingSSESplitter()
                    for try await byte in bytes {
                        guard let payload = splitter.consume(byte) else { continue }
                        if let document = try? JSONDecoder().decode(NowPlayingDocument.self, from: Data(payload.utf8)) {
                            continuation.yield(document)
                        }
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
