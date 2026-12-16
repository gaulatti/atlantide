import Foundation
import XCTest
@testable import AtlantideResilience

final class ChannelLibraryNowPlayingURLTests: XCTestCase {
    func testHTTPSNowPlayingURLIsKept() throws {
        let channel = try decodeChannel(nowPlayingField: #""nowPlayingUrl":"https://palazzo.example.test/now-playing/v1/channel-1""#)

        XCTAssertEqual(channel.nowPlayingUrl, URL(string: "https://palazzo.example.test/now-playing/v1/channel-1"))
    }

    func testHTTPNowPlayingURLIsKept() throws {
        let channel = try decodeChannel(nowPlayingField: #""nowPlayingUrl":"http://palazzo.example.test/np""#)

        XCTAssertEqual(channel.nowPlayingUrl, URL(string: "http://palazzo.example.test/np"))
    }

    func testNullOrAbsentNowPlayingURLReadsAsNil() throws {
        XCTAssertNil(try decodeChannel(nowPlayingField: #""nowPlayingUrl":null"#).nowPlayingUrl)
        XCTAssertNil(try decodeChannel(nowPlayingField: nil).nowPlayingUrl)
    }

    func testNonWebSchemesReadAsNil() throws {
        for value in ["ftp://palazzo.example.test/np", "file:///etc/np.json", "javascript:alert(1)", "ws://palazzo.example.test/np"] {
            let channel = try decodeChannel(nowPlayingField: #""nowPlayingUrl":"\#(value)""#)
            XCTAssertNil(channel.nowPlayingUrl, value)
        }
    }

    func testNonStringNowPlayingURLReadsAsNilAndTheChannelStillDecodes() throws {
        let channel = try decodeChannel(nowPlayingField: #""nowPlayingUrl":42"#)

        XCTAssertNil(channel.nowPlayingUrl)
        XCTAssertEqual(channel.id, "channel-1")
        XCTAssertEqual(channel.streamUrl, "https://media.example.test/live.m3u8")
    }

    func testMissingRequiredFieldStillFailsTheChannel() {
        let json = #"{"tvgName":"No id","streamUrl":"https://media.example.test/live.m3u8","medium":"automatic"}"#

        XCTAssertThrowsError(try JSONDecoder().decode(CelestiChannel.self, from: Data(json.utf8)))
    }

    // A remote play command closes the active group, so the URL has to come from the library itself.
    func testURLOfALoadedChannelIsAnsweredWithoutAnotherRequest() async throws {
        let client = FakeLibraryHTTPClient(pages: ["a/1": page(["one"], total: 1)])
        let service = libraryService(client)
        _ = try await service.channels(
            deviceID: "tv", group: CelestiChannelGroupSummary(id: "a", name: "A", channelCount: 1, kind: .source), page: 1
        )

        let url = await service.nowPlayingURL(deviceID: "tv", channelID: "one")

        XCTAssertEqual(url, URL(string: "https://palazzo.example.test/one"))
        let paths = await client.paths
        XCTAssertEqual(paths, ["a/1"])
    }

    func testURLOfAnUnloadedChannelIsFoundInALaterGroupAndPage() async {
        let client = FakeLibraryHTTPClient(pages: [
            "a/1": page(["one"], total: 1),
            "b/1": page(["two"], total: 2),
            "b/2": page(["three"], total: 2),
        ])
        let service = libraryService(client)

        let url = await service.nowPlayingURL(deviceID: "tv", channelID: "three")

        XCTAssertEqual(url, URL(string: "https://palazzo.example.test/three"))
        let paths = await client.paths
        XCTAssertEqual(paths, ["summaries", "a/1", "b/1", "b/2"])
    }

    func testAChannelInNoGroupIsRememberedAsHavingNoURL() async {
        let client = FakeLibraryHTTPClient(pages: ["a/1": page(["one"], total: 1), "b/1": page([], total: 2)])
        let service = libraryService(client)

        let first = await service.nowPlayingURL(deviceID: "tv", channelID: "missing")
        let second = await service.nowPlayingURL(deviceID: "tv", channelID: "missing")

        XCTAssertNil(first)
        XCTAssertNil(second)
        let paths = await client.paths
        XCTAssertEqual(paths, ["summaries", "a/1", "b/1"])
    }

    func testAFailedOrCutShortSearchIsTriedAgain() async {
        let failing = FakeLibraryHTTPClient(pages: ["b/1": page(["two"], total: 1)])
        let limited = FakeLibraryHTTPClient(pages: ["a/1": page(["one"], total: 1), "b/1": page(["two"], total: 1)])
        let failingService = libraryService(failing)
        let limitedService = libraryService(limited)

        _ = await failingService.nowPlayingURL(deviceID: "tv", channelID: "missing")
        _ = await failingService.nowPlayingURL(deviceID: "tv", channelID: "missing")
        let cutShort = await limitedService.nowPlayingURL(deviceID: "tv", channelID: "two", maxPages: 1)
        let complete = await limitedService.nowPlayingURL(deviceID: "tv", channelID: "two")

        XCTAssertNil(cutShort)
        XCTAssertEqual(complete, URL(string: "https://palazzo.example.test/two"))
        let paths = await failing.paths
        XCTAssertEqual(paths.filter { $0 == "summaries" }.count, 2)
    }

    func testNoURLWhenTheGroupsCannotBeRead() async {
        let service = libraryService(FakeLibraryHTTPClient(pages: [:], summariesFail: true))

        let url = await service.nowPlayingURL(deviceID: "tv", channelID: "one")

        XCTAssertNil(url)
    }

    // MARK: - Fixtures

    private func libraryService(_ client: FakeLibraryHTTPClient) -> ChannelLibraryService {
        ChannelLibraryService(endpoint: URL(string: "https://api.example.test/groups")!, client: client)
    }

    private func page(_ ids: [String], total: Int) -> String {
        let channels = ids.map {
            #"{"id":"\#($0)","tvgName":"N","streamUrl":"https://s.example.test/\#($0)","medium":"radio","nowPlayingUrl":"https://palazzo.example.test/\#($0)"}"#
        }
        return #"{"data":[\#(channels.joined(separator: ","))],"total":\#(total),"page":1,"limit":100}"#
    }

    private func decodeChannel(nowPlayingField: String?) throws -> CelestiChannel {
        let extra = nowPlayingField.map { ",\($0)" } ?? ""
        let json = """
        {"id":"channel-1","tvgName":"Radio One","tvgLogo":null,"streamUrl":"https://media.example.test/live.m3u8","groupTitle":null,"medium":"automatic"\(extra)}
        """
        return try JSONDecoder().decode(CelestiChannel.self, from: Data(json.utf8))
    }
}

/// Two groups, `a` and `b`; pages are keyed `group/page` and a missing page is a failure.
private actor FakeLibraryHTTPClient: ChannelLibraryHTTPClient {
    private let pages: [String: String]
    private let summariesFail: Bool
    private(set) var paths: [String] = []

    init(pages: [String: String], summariesFail: Bool = false) {
        self.pages = pages
        self.summariesFail = summariesFail
    }

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        let url = request.url!
        let body: String?
        if url.lastPathComponent == "summaries" {
            paths.append("summaries")
            body = summariesFail ? nil : """
            [{"id":"empty","name":"E","channelCount":0,"kind":"source"},\
            {"id":"a","name":"A","channelCount":1,"kind":"source"},\
            {"id":"b","name":"B","channelCount":2,"kind":"source"}]
            """
        } else {
            let group = url.deletingLastPathComponent().lastPathComponent
            let page = URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems![0].value!
            paths.append("\(group)/\(page)")
            body = pages["\(group)/\(page)"]
        }
        guard let body else { throw URLError(.notConnectedToInternet) }
        return (Data(body.utf8), HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
    }
}
