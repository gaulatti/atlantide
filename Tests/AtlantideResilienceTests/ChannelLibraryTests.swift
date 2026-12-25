import Foundation
import Testing
@testable import AtlantideResilience

@Test func smartSummaryDecodesFirstWithAnAccessibleRankingIcon() async throws {
    let client = ScriptedChannelLibraryClient(responses: [
        .json(
            """
            [
              {"id":"smart:most-viewed","name":"Most viewed","channelCount":2,"kind":"smart"},
              {"id":"collection-a","name":"Favorites","channelCount":1,"kind":"collection"},
              {"id":"source:bmV3cw","name":"News","channelCount":3,"kind":"source"}
            ]
            """
        ),
    ])
    let service = ChannelLibraryService(
        endpoint: URL(string: "http://localhost:3000/channel-groups/for-device")!,
        client: client
    )

    let summaries = try await service.groupSummaries(deviceID: "LOCAL-OPERATOR-TV")

    #expect(summaries.map(\.id) == ["smart:most-viewed", "collection-a", "source:bmV3cw"])
    #expect(summaries.map(\.kind) == [.smart, .collection, .source])
    #expect(summaries.map { $0.kind.systemImage } == ["chart.bar.fill", "rectangle.stack.fill", "tray.full.fill"])
    let requests = await client.requests
    #expect(requests.count == 1)
    #expect(requests[0].url?.path == "/channel-groups/for-device/summaries")
    #expect(requests[0].value(forHTTPHeaderField: "X-Device-ID") == "LOCAL-OPERATOR-TV")
}

@Test func absentSmartSummaryLeavesExistingKindsAndOrderUnchanged() async throws {
    let client = ScriptedChannelLibraryClient(responses: [
        .json(
            """
            [
              {"id":"collection-a","name":"Favorites","channelCount":1,"kind":"collection"},
              {"id":"source:bmV3cw","name":"News","channelCount":3,"kind":"source"}
            ]
            """
        ),
    ])
    let service = ChannelLibraryService(
        endpoint: URL(string: "http://localhost:3000/channel-groups/for-device")!,
        client: client
    )

    let summaries = try await service.groupSummaries(deviceID: "LOCAL-OPERATOR-TV")

    #expect(summaries.map(\.id) == ["collection-a", "source:bmV3cw"])
    #expect(summaries.map(\.kind) == [.collection, .source])
}

@Test func smartPagesUseTheGenericEndpointAndPreserveServerRankingAcrossMerge() async throws {
    let client = ScriptedChannelLibraryClient(responses: [
        .json(channelPage(ids: ["rank-1", "rank-2"], total: 3, page: 1, limit: 2)),
        .json(channelPage(ids: ["rank-3"], total: 3, page: 2, limit: 2)),
    ])
    let service = ChannelLibraryService(
        endpoint: URL(string: "http://localhost:3000/channel-groups/for-device")!,
        client: client
    )
    let summary = CelestiChannelGroupSummary(
        id: "smart:most-viewed",
        name: "Most viewed",
        channelCount: 3,
        kind: .smart
    )

    let first = try await service.channels(deviceID: "LOCAL-OPERATOR-TV", group: summary, page: 1, limit: 2)
    let second = try await service.channels(deviceID: "LOCAL-OPERATOR-TV", group: summary, page: 2, limit: 2)
    let merged = first.appendingPage(second)

    #expect(merged.channels.map(\.id) == ["rank-1", "rank-2", "rank-3"])
    #expect(merged.total == 3)
    let requests = await client.requests
    #expect(requests.map { $0.url?.path } == [
        "/channel-groups/for-device/smart:most-viewed/channels",
        "/channel-groups/for-device/smart:most-viewed/channels",
    ])
    #expect(URLComponents(url: requests[0].url!, resolvingAgainstBaseURL: false)?.queryItems == [
        URLQueryItem(name: "page", value: "1"),
        URLQueryItem(name: "limit", value: "2"),
    ])
    #expect(URLComponents(url: requests[1].url!, resolvingAgainstBaseURL: false)?.queryItems == [
        URLQueryItem(name: "page", value: "2"),
        URLQueryItem(name: "limit", value: "2"),
    ])
}

@Test func explicitRadioMediumSurvivesChannelLibraryDecoding() async throws {
    let client = ScriptedChannelLibraryClient(responses: [
        .json(
            """
            {"data":[{"id":"radio-one","tvgName":"Radio One","tvgLogo":null,"streamUrl":"https://media.invalid/radio.mp3","groupTitle":"Radio","medium":"radio"}],"total":1,"page":1,"limit":20}
            """
        ),
    ])
    let service = ChannelLibraryService(
        endpoint: URL(string: "http://localhost:3000/channel-groups/for-device")!,
        client: client
    )
    let summary = CelestiChannelGroupSummary(
        id: "collection-radio",
        name: "Radio",
        channelCount: 1,
        kind: .collection
    )

    let page = try await service.channels(
        deviceID: "LOCAL-OPERATOR-TV",
        group: summary,
        page: 1,
        limit: 20
    )

    #expect(page.channels.first?.medium == .radio)
}

@Test func debugAPIBaseValidationRejectsAmbiguousOrCredentialedURLs() throws {
    #expect(try CelestiAPIConfiguration.validatedBaseURL("http://localhost:3000") == URL(string: "http://localhost:3000"))
    #expect(throws: CelestiAPIConfigurationError.invalidDebugBaseURL) {
        try CelestiAPIConfiguration.validatedBaseURL("localhost:3000")
    }
    #expect(throws: CelestiAPIConfigurationError.invalidDebugBaseURL) {
        try CelestiAPIConfiguration.validatedBaseURL("https://user:secret@example.test")
    }
    #expect(throws: CelestiAPIConfigurationError.invalidDebugBaseURL) {
        try CelestiAPIConfiguration.validatedBaseURL("https://example.test?target=other")
    }
}

private func channelPage(ids: [String], total: Int, page: Int, limit: Int) -> String {
    let channels = ids.map { id in
        """
        {"id":"\(id)","tvgName":"\(id)","tvgLogo":null,"streamUrl":"https://media.invalid/\(id).m3u8","groupTitle":null,"medium":"automatic"}
        """
    }.joined(separator: ",")
    return """
    {"data":[\(channels)],"total":\(total),"page":\(page),"limit":\(limit)}
    """
}

private func openGroup(
    lastPlayed: String?,
    _ responses: [ScriptedChannelLibraryClient.Response]
) async throws -> (opening: CelestiGroupOpening?, requests: Int) {
    let client = ScriptedChannelLibraryClient(responses: responses)
    let service = ChannelLibraryService(
        endpoint: URL(string: "http://localhost:3000/channel-groups/for-device")!,
        client: client
    )
    let summary = CelestiChannelGroupSummary(id: "news", name: "News", channelCount: 5, kind: .collection)
    let opening = try await service.opening(deviceID: "TV", group: summary, lastPlayedID: lastPlayed, limit: 2)
    return (opening, await client.requests.count)
}

@Test func aGroupReopensOnTheLastChannelPlayed() async throws {
    let page1 = ScriptedChannelLibraryClient.Response.json(channelPage(ids: ["a", "b"], total: 5, page: 1, limit: 2))
    let page2 = ScriptedChannelLibraryClient.Response.json(channelPage(ids: ["c", "d"], total: 5, page: 2, limit: 2))

    let onFirstPage = try await openGroup(lastPlayed: "b", [page1])
    #expect(onFirstPage.opening?.channel.id == "b")
    #expect(onFirstPage.requests == 1)

    let onLaterPage = try await openGroup(lastPlayed: "d", [page1, page2])
    #expect(onLaterPage.opening?.channel.id == "d")
    #expect(onLaterPage.opening?.page == 2)
    #expect(onLaterPage.opening?.group.channels.map(\.id) == ["a", "b", "c", "d"])
}

@Test func aGroupWithoutTheLastChannelOpensOnItsFirst() async throws {
    let page1 = ScriptedChannelLibraryClient.Response.json(channelPage(ids: ["a", "b"], total: 3, page: 1, limit: 2))
    let page2 = ScriptedChannelLibraryClient.Response.json(channelPage(ids: ["c"], total: 3, page: 2, limit: 2))

    for result in [
        try await openGroup(lastPlayed: "elsewhere", [page1, page2]),
        try await openGroup(lastPlayed: nil, [page1]),
        try await openGroup(lastPlayed: "c", [page1, .json("{}", status: 500)]),
    ] {
        #expect(result.opening?.channel.id == "a")
        #expect(result.opening?.page == 1)
        #expect(result.opening?.group.channels.count == 2)
    }

    let empty = try await openGroup(
        lastPlayed: "a", [.json(channelPage(ids: [], total: 0, page: 1, limit: 2))])
    #expect(empty.opening == nil)
}

@Test func theLastPlayedChannelSurvivesARelaunch() throws {
    let defaults = try #require(UserDefaults(suiteName: "ChannelLibraryTests-\(UUID().uuidString)"))
    LastPlayedChannelStore(defaults: defaults).save("sky")
    #expect(LastPlayedChannelStore(defaults: defaults).load() == "sky")
}

private actor ScriptedChannelLibraryClient: ChannelLibraryHTTPClient {
    enum Response: Sendable {
        case json(String, status: Int = 200)
    }

    private var responses: [Response]
    private(set) var requests: [URLRequest] = []

    init(responses: [Response]) {
        self.responses = responses
    }

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        requests.append(request)
        let response = responses.removeFirst()
        switch response {
        case let .json(body, status):
            return (
                Data(body.utf8),
                HTTPURLResponse(
                    url: request.url!,
                    statusCode: status,
                    httpVersion: nil,
                    headerFields: ["Content-Type": "application/json"]
                )!
            )
        }
    }
}
