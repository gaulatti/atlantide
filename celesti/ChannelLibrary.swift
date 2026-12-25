import Foundation
import OSLog

enum CelestiChannelGroupKind: String, Codable, Equatable {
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

struct CelestiChannelGroupSummary: Codable, Identifiable, Equatable {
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

    /// This group as the channel guide for `channel`: unchanged when the group already lists it, otherwise with the
    /// channel first, so a channel the server sent still opens in the player with the guide and channel up/down.
    func presenting(_ channel: CelestiChannel) -> CelestiChannelGroup {
        guard !channels.contains(where: { $0.id == channel.id }) else { return self }
        return CelestiChannelGroup(id: id, name: name, channels: [channel] + channels, total: total + 1)
    }
}

/// The last channel this TV played full screen, whoever chose it. Leaving the player keeps it, so opening a group
/// that has the channel goes back to it.
struct LastPlayedChannelStore {
    private let defaults: UserDefaults
    private let key: String

    init(defaults: UserDefaults = .standard, key: String = "atlantide.lastPlayedChannel") {
        self.defaults = defaults
        self.key = key
    }

    func load() -> String? { defaults.string(forKey: key) }

    func save(_ channelID: String) { defaults.set(channelID, forKey: key) }
}

/// A group ready to play: its pages loaded in order through `page`, and the channel it opens on.
struct CelestiGroupOpening {
    let group: CelestiChannelGroup
    let page: Int
    let channel: CelestiChannel
}

/// The channel group the viewer last opened, kept across launches so server-sent and restored playback can open in
/// that group's guide.
struct LastChannelGroupStore {
    private let defaults: UserDefaults
    private let key: String

    init(defaults: UserDefaults = .standard, key: String = "atlantide.lastChannelGroup") {
        self.defaults = defaults
        self.key = key
    }

    func load() -> CelestiChannelGroupSummary? {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(CelestiChannelGroupSummary.self, from: $0) }
    }

    func save(_ summary: CelestiChannelGroupSummary) {
        if let data = try? JSONEncoder().encode(summary) { defaults.set(data, forKey: key) }
    }

    /// The group to present: the remembered one if the TV still has it, else the first group with channels.
    static func choose(
        remembered: CelestiChannelGroupSummary?,
        from groups: [CelestiChannelGroupSummary]
    ) -> CelestiChannelGroupSummary? {
        if let remembered, let match = groups.first(where: { $0.id == remembered.id && $0.channelCount > 0 }) {
            return match
        }
        return groups.first { $0.channelCount > 0 }
    }
}

enum CelestiChannelMedium: String, Codable, Equatable {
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
    let nowPlayingUrl: URL?

    enum CodingKeys: String, CodingKey {
        case id, tvgName, tvgLogo, streamUrl, groupTitle, medium, nowPlayingUrl
    }

    init(id: String, tvgName: String, tvgLogo: String?, streamUrl: String, groupTitle: String?, medium: CelestiChannelMedium, nowPlayingUrl: URL? = nil) {
        self.id = id
        self.tvgName = tvgName
        self.tvgLogo = tvgLogo
        self.streamUrl = streamUrl
        self.groupTitle = groupTitle
        self.medium = medium
        self.nowPlayingUrl = nowPlayingUrl
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        tvgName = try container.decode(String.self, forKey: .tvgName)
        tvgLogo = try container.decodeIfPresent(String.self, forKey: .tvgLogo)
        streamUrl = try container.decode(String.self, forKey: .streamUrl)
        groupTitle = try container.decodeIfPresent(String.self, forKey: .groupTitle)
        medium = try container.decode(CelestiChannelMedium.self, forKey: .medium)
        if let raw = try? container.decode(String.self, forKey: .nowPlayingUrl),
           let url = URL(string: raw), ["http", "https"].contains(url.scheme?.lowercased() ?? "") {
            nowPlayingUrl = url
        } else {
            nowPlayingUrl = nil
        }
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
        return CelestiChannelGroup(id: group.id, name: group.name, channels: result.data, total: result.total)
    }

    /// Opens a group on the last channel played when the group has it, otherwise on its first channel. Pages are
    /// loaded in order through the one holding the channel, so the guide lists it at its own number. Nil when the
    /// group is empty.
    func opening(
        deviceID: String,
        group: CelestiChannelGroupSummary,
        lastPlayedID: String?,
        limit: Int = 100
    ) async throws -> CelestiGroupOpening? {
        let firstPage = try await channels(deviceID: deviceID, group: group, page: 1, limit: limit)
        guard let first = firstPage.channels.first else { return nil }
        let fallback = CelestiGroupOpening(group: firstPage, page: 1, channel: first)
        guard let lastPlayedID else { return fallback }

        var loaded = firstPage
        var page = 1
        while true {
            if let channel = loaded.channels.first(where: { $0.id == lastPlayedID }) {
                return CelestiGroupOpening(group: loaded, page: page, channel: channel)
            }
            guard page * limit < loaded.total else { return fallback }
            do {
                let next = try await channels(deviceID: deviceID, group: group, page: page + 1, limit: limit)
                guard !next.channels.isEmpty else { return fallback }
                loaded = loaded.appendingPage(next)
                page += 1
            } catch {
                // Looking for the last channel must not stop a group that can already play.
                channelLibraryLog.error("Could not look further for the last channel: \(error.localizedDescription, privacy: .public)")
                return fallback
            }
        }
    }
}
