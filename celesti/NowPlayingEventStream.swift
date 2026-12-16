import Foundation

/// Carries the now-playing server-sent event stream as raw bytes so the splitter controls line framing.
nonisolated protocol NowPlayingEventTransport: Sendable {
    func events(for request: URLRequest) async throws -> AsyncThrowingStream<UInt8, Error>
}

/// The one `URLSession` call the event transport makes, so tests can stand in for the session.
nonisolated protocol NowPlayingByteSession: Sendable {
    associatedtype Bytes: AsyncSequence & Sendable where Bytes.Element == UInt8

    func bytes(for request: URLRequest, delegate: (any URLSessionTaskDelegate)?) async throws -> (Bytes, URLResponse)
}

nonisolated extension URLSession: NowPlayingByteSession {}

/// Rejects a non-2xx response and pumps the fetched bytes into the stream. The fetch is injected so
/// tests can drive both without an HTTP client.
nonisolated struct URLSessionNowPlayingEventTransport: NowPlayingEventTransport {
    private let open: @Sendable (URLRequest) async throws -> AsyncThrowingStream<UInt8, Error>

    init<Bytes: AsyncSequence & Sendable>(
        fetch: @escaping @Sendable (URLRequest) async throws -> (Bytes, URLResponse)
    ) where Bytes.Element == UInt8 {
        open = { request in
            let (bytes, response) = try await fetch(request)
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                throw URLError(.badServerResponse)
            }
            return Self.pump(bytes)
        }
    }

    init<Session: NowPlayingByteSession>(session: Session = URLSession.shared) {
        self.init { (request: URLRequest) -> (Session.Bytes, URLResponse) in
            try await session.bytes(for: request, delegate: nil)
        }
    }

    func events(for request: URLRequest) async throws -> AsyncThrowingStream<UInt8, Error> {
        try await open(request)
    }

    private static func pump<Bytes: AsyncSequence & Sendable>(
        _ bytes: Bytes
    ) -> AsyncThrowingStream<UInt8, Error> where Bytes.Element == UInt8 {
        AsyncThrowingStream { continuation in
            let pump = Task {
                do {
                    for try await byte in bytes {
                        continuation.yield(byte)
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in pump.cancel() }
        }
    }
}

/// Splits a UInt8 server-sent-event stream on LF, drops a trailing CR, keeps empty lines,
/// and dispatches the now-playing event on the blank line that ends it.
///
/// Only the `now-playing` event name is handled. Other event names and `:` comment
/// lines (keep-alives) are ignored. Returns the event's joined data payload on dispatch.
nonisolated struct NowPlayingEventSplitter: Sendable {
    private static let lineFeed: UInt8 = 0x0A
    private static let carriageReturn: UInt8 = 0x0D

    private var pending: [UInt8] = []
    private var eventName: String?
    private var dataLines: [String] = []

    mutating func append(_ byte: UInt8) -> String? {
        guard byte == Self.lineFeed else {
            pending.append(byte)
            return nil
        }
        if pending.last == Self.carriageReturn {
            pending.removeLast()
        }
        let line = String(decoding: pending, as: UTF8.self)
        pending.removeAll(keepingCapacity: true)
        return consume(line: line)
    }

    private mutating func consume(line: String) -> String? {
        if line.isEmpty {
            let payload = eventName == "now-playing" && !dataLines.isEmpty
                ? dataLines.joined(separator: "\n")
                : nil
            eventName = nil
            dataLines = []
            return payload
        }
        if line.hasPrefix(":") {
            return nil
        }
        let name: Substring
        var value: Substring
        if let colon = line.firstIndex(of: ":") {
            name = line[..<colon]
            value = line[line.index(after: colon)...]
            if value.first == " " {
                value = value.dropFirst()
            }
        } else {
            name = line[...]
            value = ""
        }
        switch name {
        case "event":
            eventName = String(value)
        case "data":
            dataLines.append(String(value))
        default:
            break
        }
        return nil
    }
}
