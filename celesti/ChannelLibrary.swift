import Foundation
import OSLog

enum CelestiChannelGroupKind: String, Decodable, Equatable {
    case collection
    case source
    case smart

    var systemImage: String {
        switch self {
        case .collection: "rectangle.stack.fill"
        case .source: "tray.full.fill"
        case .smart: "chart.bar.fill"
        }
    }
}

struct CelestiChannelGroupSummary: Decodable, Identifiable, Equatable {
    let id: String
    let name: String
    let channelCount: Int
    let kind: CelestiChannelGroupKind
}

struct CelestiChannelGroup: Identifiable, Equatable {
    let id: String
    let name: String
    let channels: [CelestiChannel]
    let total: Int

    func appendingPage(_ next: CelestiChannelGroup) -> CelestiChannelGroup {
        precondition(id == next.id, "Cannot combine pages from different channel groups")
        let known = Set(channels.map(\.id))
        let newChannels = next.channels.filter { !known.contains($0.id) }
        return CelestiChannelGroup(
            id: id,
            name: name,
            channels: channels + newChannels,
            total: next.total
        )
    }
}

enum CelestiChannelMedium: String, Decodable, Equatable {
    case television
    case radio
    case automatic
}

struct CelestiChannel: Decodable, Identifiable, Equatable {
    let id: String
    let tvgName: String
    let tvgLogo: String?
    let streamUrl: String
    let groupTitle: String?
    let medium: CelestiChannelMedium
    /// Palazzo now-playing document for this channel. Lenient: a value that is not a string,
    /// or not an http or https URL, reads as nil and does not fail the channel.
    let nowPlayingUrl: URL?

    private enum CodingKeys: String, CodingKey {
        case id, tvgName, tvgLogo, streamUrl, groupTitle, medium, nowPlayingUrl
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        tvgName = try container.decode(String.self, forKey: .tvgName)
        tvgLogo = try container.decodeIfPresent(String.self, forKey: .tvgLogo)
        streamUrl = try container.decode(String.self, forKey: .streamUrl)
        groupTitle = try container.decodeIfPresent(String.self, forKey: .groupTitle)
        medium = try container.decode(CelestiChannelMedium.self, forKey: .medium)
        nowPlayingUrl = webURL(try? container.decodeIfPresent(String.self, forKey: .nowPlayingUrl))
    }
}

private let channelLibraryLog = Logger(subsystem: "com.gaulatti.celesti", category: "ChannelLibrary")

private struct CelestiChannelPage: Decodable {
    let data: [CelestiChannel]
    let total: Int
    let page: Int
    let limit: Int
}

nonisolated protocol ChannelLibraryHTTPClient: Sendable {
    func data(for request: URLRequest) async throws -> (Data, URLResponse)
}

nonisolated struct URLSessionChannelLibraryHTTPClient: ChannelLibraryHTTPClient {
    let session: URLSession

    init(session: URLSession = .shared) {
        self.session = session
    }

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        try await session.data(for: request)
    }
}

final class ChannelLibraryService {
    private let endpoint: URL
    private let client: any ChannelLibraryHTTPClient
    /// `nowPlayingUrl` of every channel seen so far, by channel ID; a stored nil means it has none.
    /// Kept here because a remote play command names only the channel, with no group open.
    private var nowPlayingURLs: [String: URL?] = [:]

    init(
        endpoint: URL = CelestiAPIConfiguration.endpoint("channel-groups/for-device"),
        client: any ChannelLibraryHTTPClient = URLSessionChannelLibraryHTTPClient()
    ) {
        self.endpoint = endpoint
        self.client = client
    }

    func groupSummaries(deviceID: String) async throws -> [CelestiChannelGroupSummary] {
        let url = endpoint.appendingPathComponent("summaries")
        var request = URLRequest(url: url)
        request.setValue(deviceID, forHTTPHeaderField: "X-Device-ID")
        let (data, response) = try await client.data(for: request)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw URLError(.badServerResponse)
        }
        return try JSONDecoder().decode([CelestiChannelGroupSummary].self, from: data)
    }

    func channels(
        deviceID: String,
        group: CelestiChannelGroupSummary,
        page: Int,
        limit: Int = 100
    ) async throws -> CelestiChannelGroup {
        var components = URLComponents(
            url: endpoint
                .appendingPathComponent(group.id)
                .appendingPathComponent("channels"),
            resolvingAgainstBaseURL: false
        )!
        components.queryItems = [
            URLQueryItem(name: "page", value: String(page)),
            URLQueryItem(name: "limit", value: String(limit)),
        ]
        var request = URLRequest(url: components.url!)
        request.setValue(deviceID, forHTTPHeaderField: "X-Device-ID")
        let (data, response) = try await client.data(for: request)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw URLError(.badServerResponse)
        }
        let result = try JSONDecoder().decode(CelestiChannelPage.self, from: data)
        for channel in result.data {
            guard let url = URL(string: channel.streamUrl), url.scheme != nil else {
                channelLibraryLog.error("Channel \(channel.id, privacy: .public) has an invalid authoritative stream URL")
                throw URLError(.badURL)
            }
        }
        for channel in result.data {
            nowPlayingURLs.updateValue(channel.nowPlayingUrl, forKey: channel.id)
        }
        return CelestiChannelGroup(id: group.id, name: group.name, channels: result.data, total: result.total)
    }

    /// The Palazzo now-playing URL of a channel. Answers from the pages already loaded; otherwise
    /// reads the device's groups, at most `maxPages` pages, until the channel turns up.
    func nowPlayingURL(deviceID: String, channelID: String, maxPages: Int = 50) async -> URL? {
        if let known = nowPlayingURLs[channelID] { return known }
        guard let groups = try? await groupSummaries(deviceID: deviceID) else { return nil }
        var pagesLeft = maxPages
        var searchedEverything = true
        for group in groups where group.channelCount > 0 {
            var page = 1
            var seen = 0
            var total = 1
            while seen < total {
                guard pagesLeft > 0, !Task.isCancelled,
                      let next = try? await channels(deviceID: deviceID, group: group, page: page) else {
                    searchedEverything = false
                    break
                }
                pagesLeft -= 1
                if let known = nowPlayingURLs[channelID] { return known }
                guard !next.channels.isEmpty else { break }
                seen += next.channels.count
                total = next.total
                page += 1
            }
        }
        // Remember a channel that is in no group, but not one a failure or the limit may have hidden.
        if searchedEverything {
            nowPlayingURLs.updateValue(nil, forKey: channelID)
        }
        return nil
    }
}
