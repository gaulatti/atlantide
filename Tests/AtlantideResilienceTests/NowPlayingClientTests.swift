import Foundation
import XCTest
@testable import AtlantideResilience

/// Now-playing JSON client and artwork cache tests. Every HTTP call goes to a mock (gaulatti/atlantide#45).
final class NowPlayingClientTests: XCTestCase {
    private let documentURL = URL(string: "https://palazzo.gaulatti.com/now-playing.json")!

    private let v1Document = """
    {
      "version": 1,
      "station": { "name": "Palazzo" },
      "kind": "song",
      "title": "Io domani",
      "artist": "Marcella Bella",
      "album": "Le mie più belle canzoni",
      "coverUrl": "https://palazzo.gaulatti.com/cover/42.jpg",
      "startedAt": "2026-12-15T21:04:05Z",
      "durationSeconds": 214.3,
      "playbackId": "song-playback-42"
    }
    """

    private func data(_ json: String) -> Data {
        Data(json.utf8)
    }

    func testV1DocumentLoadsTheSong() async {
        let http = MockNowPlayingHTTPClient(responses: [documentURL: data(v1Document)])
        let song = await NowPlayingClient(http: http).load(from: documentURL.absoluteString)

        XCTAssertEqual(
            song,
            NowPlaying(
                title: "Io domani",
                artist: "Marcella Bella",
                album: "Le mie più belle canzoni",
                coverURL: URL(string: "https://palazzo.gaulatti.com/cover/42.jpg"),
                playbackId: "song-playback-42"
            )
        )
        let requests = await http.requests
        XCTAssertEqual(requests, [documentURL])
    }

    func testUnknownFieldsAreIgnored() async {
        let json = """
        {
          "version": 1,
          "station": { "name": "Palazzo", "frequency": "101.5" },
          "kind": "song",
          "title": "Io domani",
          "futureObject": { "nested": [1, 2, 3] },
          "futureFlag": true,
          "artist": "Marcella Bella"
        }
        """
        let http = MockNowPlayingHTTPClient(responses: [documentURL: data(json)])
        let song = await NowPlayingClient(http: http).load(from: documentURL.absoluteString)
        XCTAssertEqual(song, NowPlaying(title: "Io domani", artist: "Marcella Bella"))
    }

    func testAllNullFieldsGiveNoSong() async {
        let json = """
        {
          "version": 1,
          "station": { "name": null },
          "kind": "spot",
          "title": null,
          "artist": "",
          "album": null,
          "coverUrl": null,
          "playbackId": null
        }
        """
        let http = MockNowPlayingHTTPClient(responses: [documentURL: data(json)])
        let song = await NowPlayingClient(http: http).load(from: documentURL.absoluteString)
        XCTAssertNil(song)
    }

    func testOneNonNullFieldStillGivesASong() async {
        let json = """
        {"version": 1, "station": {"name": null}, "kind": "live", "title": null, "album": "Live album", "coverUrl": null}
        """
        let http = MockNowPlayingHTTPClient(responses: [documentURL: data(json)])
        let song = await NowPlayingClient(http: http).load(from: documentURL.absoluteString)
        XCTAssertEqual(song, NowPlaying(album: "Live album"))
    }

    func testBlankCoverURLIsAbsentAndTheTitleStays() async {
        let json = """
        {"version": 1, "station": {"name": "Palazzo"}, "kind": "song", "title": "Io domani", "coverUrl": ""}
        """
        let http = MockNowPlayingHTTPClient(responses: [documentURL: data(json)])
        let song = await NowPlayingClient(http: http).load(from: documentURL.absoluteString)
        XCTAssertEqual(song, NowPlaying(title: "Io domani"))
    }

    func testUnsupportedVersionGivesNoSong() async {
        let json = v1Document.replacingOccurrences(of: "\"version\": 1", with: "\"version\": 2")
        let http = MockNowPlayingHTTPClient(responses: [documentURL: data(json)])
        let song = await NowPlayingClient(http: http).load(from: documentURL.absoluteString)
        XCTAssertNil(song)
    }

    func testMissingRequiredFieldGivesNoSong() async {
        let json = """
        {"version": 1, "station": {"name": "Palazzo"}, "title": "Io domani"}
        """
        let http = MockNowPlayingHTTPClient(responses: [documentURL: data(json)])
        let song = await NowPlayingClient(http: http).load(from: documentURL.absoluteString)
        XCTAssertNil(song)
    }

    func testMalformedJSONGivesNoSong() async {
        let http = MockNowPlayingHTTPClient(responses: [documentURL: data("{not json")])
        let song = await NowPlayingClient(http: http).load(from: documentURL.absoluteString)
        XCTAssertNil(song)
    }

    func testFailedRequestGivesNoSong() async {
        let http = MockNowPlayingHTTPClient(responses: [:])
        let song = await NowPlayingClient(http: http).load(from: documentURL.absoluteString)
        XCTAssertNil(song)
        let requests = await http.requests
        XCTAssertEqual(requests, [documentURL])
    }

    func testAbsentNowPlayingURLMakesNoRequest() async {
        let http = MockNowPlayingHTTPClient(responses: [documentURL: data(v1Document)])
        let client = NowPlayingClient(http: http)

        let absent = await client.load(from: nil)
        let blank = await client.load(from: "   ")
        let empty = await client.load(from: "")

        XCTAssertNil(absent)
        XCTAssertNil(blank)
        XCTAssertNil(empty)
        let requests = await http.requests
        XCTAssertEqual(requests, [])
    }

    func testUnparsableNowPlayingURLMakesNoRequest() async {
        let http = MockNowPlayingHTTPClient(responses: [:])
        let song = await NowPlayingClient(http: http).load(from: "http://[::1")
        XCTAssertNil(song)
        let requests = await http.requests
        XCTAssertEqual(requests, [])
    }

    // MARK: Artwork cache

    func testArtworkIsFetchedOncePerURL() async {
        let coverURL = URL(string: "https://palazzo.gaulatti.com/cover/42.jpg")!
        let http = MockNowPlayingHTTPClient(responses: [coverURL: Data([0xFF, 0xD8])])
        let cache = NowPlayingArtworkCache(http: http)

        let first = await cache.artwork(for: coverURL)
        let second = await cache.artwork(for: coverURL)

        XCTAssertEqual(first, Data([0xFF, 0xD8]))
        XCTAssertEqual(second, Data([0xFF, 0xD8]))
        let requests = await http.requests
        XCTAssertEqual(requests, [coverURL])
    }

    func testFailedArtworkFetchIsRetriedOnTheNextRequest() async {
        let coverURL = URL(string: "https://palazzo.gaulatti.com/cover/43.jpg")!
        let http = MockNowPlayingHTTPClient(responses: [:])
        let cache = NowPlayingArtworkCache(http: http)

        let failed = await cache.artwork(for: coverURL)
        XCTAssertNil(failed)

        await http.setResponse(Data([0x01]), for: coverURL)
        let recovered = await cache.artwork(for: coverURL)
        XCTAssertEqual(recovered, Data([0x01]))
        let requests = await http.requests
        XCTAssertEqual(requests, [coverURL, coverURL])
    }

    func testDifferentArtworkURLsAreFetchedSeparately() async {
        let firstURL = URL(string: "https://palazzo.gaulatti.com/cover/1.jpg")!
        let secondURL = URL(string: "https://palazzo.gaulatti.com/cover/2.jpg")!
        let http = MockNowPlayingHTTPClient(responses: [firstURL: Data([1]), secondURL: Data([2])])
        let cache = NowPlayingArtworkCache(http: http)

        let one = await cache.artwork(for: firstURL)
        let two = await cache.artwork(for: secondURL)

        XCTAssertEqual(one, Data([1]))
        XCTAssertEqual(two, Data([2]))
        let requests = await http.requests
        XCTAssertEqual(requests, [firstURL, secondURL])
    }

    // MARK: URLSession adapter

    func testURLSessionClientReturnsBodyOfASuccessfulResponse() async throws {
        StubURLProtocol.status = 200
        StubURLProtocol.body = Data("ok".utf8)
        let client = URLSessionNowPlayingHTTPClient(session: makeStubbedSession())

        let body = try await client.data(from: documentURL)
        XCTAssertEqual(body, Data("ok".utf8))
    }

    func testURLSessionClientThrowsOnAServerError() async {
        StubURLProtocol.status = 503
        StubURLProtocol.body = Data()
        let client = URLSessionNowPlayingHTTPClient(session: makeStubbedSession())

        do {
            _ = try await client.data(from: documentURL)
            XCTFail("A 503 response must throw")
        } catch let error as URLError {
            XCTAssertEqual(error.code, .badServerResponse)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    private func makeStubbedSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]
        return URLSession(configuration: configuration)
    }
}

/// A mock of the now-playing HTTP seam. A URL without a response fails, like an unreachable server.
private actor MockNowPlayingHTTPClient: NowPlayingHTTPClient {
    private var responses: [URL: Data]
    private(set) var requests: [URL] = []

    init(responses: [URL: Data]) {
        self.responses = responses
    }

    func setResponse(_ data: Data, for url: URL) {
        responses[url] = data
    }

    func data(from url: URL) async throws -> Data {
        requests.append(url)
        guard let data = responses[url] else { throw URLError(.cannotConnectToHost) }
        return data
    }
}

/// Answers every request in-process, so the URLSession adapter runs without the network.
private final class StubURLProtocol: URLProtocol {
    nonisolated(unsafe) static var status = 200
    nonisolated(unsafe) static var body = Data()

    override class func canInit(with request: URLRequest) -> Bool {
        true
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        guard let url = request.url,
              let response = HTTPURLResponse(url: url, statusCode: Self.status, httpVersion: nil, headerFields: nil) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Self.body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
