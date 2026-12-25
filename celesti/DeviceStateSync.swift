import Foundation
import OSLog

nonisolated private let stateSyncLog = Logger(subsystem: "com.gaulatti.celesti", category: "DeviceStateSync")

/// One command from Mattone's command stream (`GET /sse/events`).
nonisolated struct CelestiCommand: Codable, Equatable, Sendable {
    let type: String
    let videoId: String?
    let url: String?
    let title: String?
    let name: String?
    let logo: String?
    let delta: Int?
    let deviceCode: String?
    let nickname: String?
    let quadrant: Int?
    let layoutMode: String?
    let channelId: String?
    let medium: CelestiChannelMedium?
    // Kept for compatibility with the short-lived Atlantide command shape.
    let mode: String?
    let nowPlayingUrl: String?

    init(
        type: String,
        videoId: String? = nil,
        url: String? = nil,
        title: String? = nil,
        name: String? = nil,
        logo: String? = nil,
        delta: Int? = nil,
        deviceCode: String? = nil,
        nickname: String? = nil,
        quadrant: Int? = nil,
        layoutMode: String? = nil,
        channelId: String? = nil,
        medium: CelestiChannelMedium? = nil,
        mode: String? = nil,
        nowPlayingUrl: String? = nil
    ) {
        self.type = type
        self.videoId = videoId
        self.url = url
        self.title = title
        self.name = name
        self.logo = logo
        self.delta = delta
        self.deviceCode = deviceCode
        self.nickname = nickname
        self.quadrant = quadrant
        self.layoutMode = layoutMode
        self.channelId = channelId
        self.medium = medium
        self.mode = mode
        self.nowPlayingUrl = nowPlayingUrl
    }

    /// The library channel a single-layout `m3u` command plays, or nil when it is not one (quad, emergency, no channel
    /// id or no usable URL).
    var singlePlaybackChannel: CelestiChannel? {
        guard type == "m3u",
              (layoutMode ?? "single") == "single",
              let channelId, !channelId.isEmpty,
              let url, let parsed = URL(string: url), parsed.scheme != nil else { return nil }
        return CelestiChannel(
            id: channelId,
            tvgName: name ?? title ?? "Live stream",
            tvgLogo: logo,
            streamUrl: url,
            groupTitle: nil,
            medium: medium ?? .automatic,
            nowPlayingUrl: nowPlayingUrl.flatMap(URL.init(string:))
        )
    }

    /// The single-layout `m3u` command that plays `channel` as Mattone would send it, so a choice made in the channel
    /// library can be played again after an app restart.
    static func singlePlayback(of channel: CelestiChannel) -> CelestiCommand {
        CelestiCommand(
            type: "m3u",
            url: channel.streamUrl,
            title: channel.tvgName,
            name: channel.tvgName,
            logo: channel.tvgLogo,
            layoutMode: "single",
            channelId: channel.id,
            medium: channel.medium,
            nowPlayingUrl: channel.nowPlayingUrl?.absoluteString
        )
    }
}

// MARK: - Wire format (pinned contract: celesti-device-state-contract v1)

/// Instants on the wire are ISO-8601 with milliseconds (`2026-12-25T00:00:00.000Z`); a value without the fraction is
/// read too.
nonisolated enum DeviceStateInstant {
    static func string(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: date)
    }

    static func date(_ string: String) -> Date? {
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = fractional.date(from: string) { return date }
        let whole = ISO8601DateFormatter()
        whole.formatOptions = [.withInternetDateTime]
        return whole.date(from: string)
    }

    /// The wire keeps milliseconds: a change is truncated to them so the TV and the server compare the same instant.
    static func truncatedToMilliseconds(_ date: Date) -> Date {
        Date(timeIntervalSince1970: (date.timeIntervalSince1970 * 1000).rounded(.down) / 1000)
    }
}

/// The device state Mattone stores, as the `state` SSE event and the `PUT /devices/me/state` 200/409 bodies carry it.
nonisolated struct DeviceServerState: Decodable, Equatable, Sendable {
    struct Slot: Decodable, Equatable, Sendable {
        let quadrant: Int
        let channelId: String
        let blocked: Bool?
    }

    let layoutMode: String
    let activeChannelId: String?
    let activeQuadrants: [Slot]
    let stateUpdatedAt: Date?
    /// The exact `m3u` payloads the legacy replay would send. Absent from a 200 body.
    let commands: [CelestiCommand]

    var layout: TelemetryLayoutMode { TelemetryLayoutMode(rawValue: layoutMode.lowercased()) ?? .single }

    init(
        layoutMode: String,
        activeChannelId: String?,
        activeQuadrants: [Slot],
        stateUpdatedAt: Date?,
        commands: [CelestiCommand]
    ) {
        self.layoutMode = layoutMode
        self.activeChannelId = activeChannelId
        self.activeQuadrants = activeQuadrants
        self.stateUpdatedAt = stateUpdatedAt
        self.commands = commands
    }

    private enum CodingKeys: String, CodingKey {
        case layoutMode, activeChannelId, activeQuadrants, stateUpdatedAt, commands
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        layoutMode = try container.decode(String.self, forKey: .layoutMode)
        activeChannelId = try container.decodeIfPresent(String.self, forKey: .activeChannelId)
        activeQuadrants = try container.decodeIfPresent([Slot].self, forKey: .activeQuadrants) ?? []
        if let raw = try container.decodeIfPresent(String.self, forKey: .stateUpdatedAt) {
            guard let date = DeviceStateInstant.date(raw) else {
                throw DecodingError.dataCorruptedError(
                    forKey: .stateUpdatedAt,
                    in: container,
                    debugDescription: "stateUpdatedAt is not an ISO-8601 instant"
                )
            }
            stateUpdatedAt = date
        } else {
            stateUpdatedAt = nil
        }
        commands = try container.decodeIfPresent([CelestiCommand].self, forKey: .commands) ?? []
    }
}

/// What the command stream delivers: a command, or (to a client that opted in with `state_sync=1`) the stored state.
nonisolated enum CommandStreamEvent: Equatable, Sendable {
    case command(CelestiCommand)
    case state(DeviceServerState)

    static func decode(_ data: Data) -> CommandStreamEvent? {
        let decoder = JSONDecoder()
        guard let command = try? decoder.decode(CelestiCommand.self, from: data) else { return nil }
        guard command.type == "state" else { return .command(command) }
        guard let state = try? decoder.decode(DeviceServerState.self, from: data) else {
            // Still consumed, so the stream's buffer moves on; the command handler ignores an unknown type.
            stateSyncLog.error("A state event could not be read; it is ignored")
            return .command(command)
        }
        return .state(state)
    }
}

/// `PUT /devices/me/state`: a change the viewer made on the TV itself.
nonisolated struct DeviceStateReport: Codable, Equatable, Sendable {
    struct Slot: Codable, Equatable, Sendable {
        let quadrant: Int
        let channelId: String
    }

    let layoutMode: TelemetryLayoutMode
    let activeChannelId: String?
    let activeQuadrants: [Slot]
    let changedAt: Date

    init(layoutMode: TelemetryLayoutMode, activeChannelId: String?, activeQuadrants: [Slot], changedAt: Date) {
        self.layoutMode = layoutMode
        // In quad and emergency the server ignores activeChannelId; in single there are no slots.
        self.activeChannelId = layoutMode == .single ? activeChannelId : nil
        self.activeQuadrants = layoutMode == .single ? [] : activeQuadrants.sorted { $0.quadrant < $1.quadrant }
        self.changedAt = DeviceStateInstant.truncatedToMilliseconds(changedAt)
    }

    /// The single layout playing `channelID`, or stopped when it is nil.
    static func single(channelID: String?, at changedAt: Date) -> DeviceStateReport {
        DeviceStateReport(layoutMode: .single, activeChannelId: channelID, activeQuadrants: [], changedAt: changedAt)
    }

    /// Whether two reports describe the same playback, whenever they were made.
    func describesSamePlayback(as other: DeviceStateReport) -> Bool {
        layoutMode == other.layoutMode && activeChannelId == other.activeChannelId
            && activeQuadrants == other.activeQuadrants
    }

    private enum CodingKeys: String, CodingKey {
        case layoutMode, activeChannelId, activeQuadrants, changedAt
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let layout = try container.decode(String.self, forKey: .layoutMode)
        guard let layoutMode = TelemetryLayoutMode(rawValue: layout) else {
            throw DecodingError.dataCorruptedError(forKey: .layoutMode, in: container, debugDescription: "unknown layout")
        }
        let raw = try container.decode(String.self, forKey: .changedAt)
        guard let changedAt = DeviceStateInstant.date(raw) else {
            throw DecodingError.dataCorruptedError(forKey: .changedAt, in: container, debugDescription: "bad instant")
        }
        self.init(
            layoutMode: layoutMode,
            activeChannelId: try container.decodeIfPresent(String.self, forKey: .activeChannelId),
            activeQuadrants: try container.decodeIfPresent([Slot].self, forKey: .activeQuadrants) ?? [],
            changedAt: changedAt
        )
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(layoutMode.rawValue, forKey: .layoutMode)
        // null is meaningful: in single it says the TV is stopped.
        if let activeChannelId {
            try container.encode(activeChannelId, forKey: .activeChannelId)
        } else {
            try container.encodeNil(forKey: .activeChannelId)
        }
        try container.encode(activeQuadrants, forKey: .activeQuadrants)
        try container.encode(DeviceStateInstant.string(changedAt), forKey: .changedAt)
    }

    func body() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(self)
    }
}

// MARK: - Decisions

/// What the TV does with the server's state (contract section 2): last writer wins.
nonisolated enum DeviceStateDecision: Equatable, Sendable {
    /// The TV holds an unacknowledged change newer than the server's: keep playing it and send the report again.
    case keepLocal
    /// Apply the server's state.
    case applyServer

    static func resolve(pending: DeviceStateReport?, serverUpdatedAt: Date?) -> DeviceStateDecision {
        guard let pending else { return .applyServer }
        guard let serverUpdatedAt else { return .keepLocal }
        return pending.changedAt > serverUpdatedAt ? .keepLocal : .applyServer
    }
}

/// What the TV is playing, as far as applying the server's state needs to know.
nonisolated struct DeviceLocalPlayback: Equatable, Sendable {
    var layout: TelemetryLayoutMode
    /// The channel the on-TV channel library is playing; that playback does not go through the remote player.
    var libraryChannelID: String?
    /// The quadrants (quad) or pool positions (emergency) with a stream.
    var occupiedSlots: [Int]

    init(layout: TelemetryLayoutMode, libraryChannelID: String? = nil, occupiedSlots: [Int] = []) {
        self.layout = layout
        self.libraryChannelID = libraryChannelID
        self.occupiedSlots = occupiedSlots
    }
}

/// How to bring the TV to the server's state (contract section 2, step 2).
nonisolated struct DeviceStateApplyPlan: Equatable, Sendable {
    let layout: TelemetryLayoutMode
    /// The layout differs from the one on screen.
    let switchesLayout: Bool
    /// Single with no command: the TV stops.
    let stopsEverything: Bool
    /// Slots of the same layout the server no longer lists.
    let slotsToStop: [Int]
    /// Commands for the m3u path, which itself leaves alone a healthy stream already playing that channel.
    let commandsToPlay: [CelestiCommand]

    static func make(server: DeviceServerState, local: DeviceLocalPlayback) -> DeviceStateApplyPlan {
        let layout = server.layout
        let switchesLayout = layout != local.layout
        var commands = server.commands.filter { $0.type == "m3u" || $0.type == "dash" }
        if layout == .single {
            // The channel library already playing that channel is not reloaded through the remote player.
            if let playing = local.libraryChannelID {
                commands.removeAll { $0.channelId == playing && isSingleLayout($0.layoutMode) }
            }
            let stops = server.commands.filter { $0.type == "m3u" || $0.type == "dash" }.isEmpty
            return DeviceStateApplyPlan(
                layout: layout,
                switchesLayout: switchesLayout,
                stopsEverything: stops,
                slotsToStop: [],
                commandsToPlay: commands
            )
        }
        let listed = Set(commands.compactMap(\.quadrant))
        let slotsToStop = switchesLayout ? [] : local.occupiedSlots.filter { !listed.contains($0) }.sorted()
        return DeviceStateApplyPlan(
            layout: layout,
            switchesLayout: switchesLayout,
            stopsEverything: false,
            slotsToStop: slotsToStop,
            commandsToPlay: commands
        )
    }
}

/// Reads a command's `layoutMode` as `LayoutMode.from` does: anything but quad or emergency is single.
private nonisolated func isSingleLayout(_ value: String?) -> Bool {
    guard let value = value?.lowercased() else { return true }
    return value != "quad" && value != "quadrant" && value != "emergency"
}

// MARK: - Persistence

/// The unacknowledged report with the commands that play it on the TV: `m3u` payloads (channel, url, title, logo,
/// medium, layout and slot), one per slot. Both are kept and cleared together.
nonisolated struct PendingDeviceState: Codable, Equatable, Sendable {
    let report: DeviceStateReport
    let playback: [CelestiCommand]

    init(report: DeviceStateReport, playback: [CelestiCommand] = []) {
        self.report = report
        self.playback = playback
    }
}

nonisolated protocol DeviceStateReportStoring: Sendable {
    func load() -> PendingDeviceState?
    func save(_ pending: PendingDeviceState)
    func clear()
}

/// The unacknowledged report and its playback survive an app restart.
nonisolated struct UserDefaultsDeviceStateReportStore: DeviceStateReportStoring, @unchecked Sendable {
    let defaults: UserDefaults
    let key: String

    init(defaults: UserDefaults = .standard, key: String = "celesti.device-state-pending-report") {
        self.defaults = defaults
        self.key = key
    }

    func load() -> PendingDeviceState? {
        guard let data = defaults.data(forKey: key) else { return nil }
        guard let pending = try? JSONDecoder().decode(PendingDeviceState.self, from: data) else {
            defaults.removeObject(forKey: key)
            return nil
        }
        return pending
    }

    func save(_ pending: PendingDeviceState) {
        guard let data = try? JSONEncoder().encode(pending) else { return }
        defaults.set(data, forKey: key)
    }

    func clear() {
        defaults.removeObject(forKey: key)
    }
}

// MARK: - Transport

nonisolated enum DeviceStateReportOutcome: Equatable, Sendable {
    /// 2xx: stored.
    case acknowledged
    /// 409: the server's state is newer; it is in the body.
    case serverNewer(DeviceServerState)
    /// 404 or 405: a server without the route (or one that does not know this device). The report is dropped.
    case unsupported
    /// 400: the server will never take this report. It is dropped.
    case rejected
    /// No answer, or one worth trying again.
    case retry
}

nonisolated struct DeviceStateAPI: Sendable {
    private let endpoint: URL
    private let client: any ChannelLibraryHTTPClient

    init(
        endpoint: URL = CelestiAPIConfiguration.endpoint("devices/me/state"),
        client: any ChannelLibraryHTTPClient = URLSessionChannelLibraryHTTPClient()
    ) {
        self.endpoint = endpoint
        self.client = client
    }

    func request(for report: DeviceStateReport, deviceCode: String, credentials: any DeviceCredentialStoring) throws -> URLRequest {
        var request = URLRequest(url: endpoint)
        request.httpMethod = "PUT"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(deviceCode, forHTTPHeaderField: "X-Device-ID")
        credentials.authorize(&request)
        request.httpBody = try report.body()
        return request
    }

    func send(_ report: DeviceStateReport, deviceCode: String, credentials: any DeviceCredentialStoring) async -> DeviceStateReportOutcome {
        guard let request = try? request(for: report, deviceCode: deviceCode, credentials: credentials) else {
            return .rejected
        }
        guard let (data, response) = try? await client.data(for: request),
              let status = (response as? HTTPURLResponse)?.statusCode else { return .retry }
        // A revoked credential is dropped, so the next attempt is made with the device code alone.
        CommandStreamAuthorization.handle(status: status, of: request, store: credentials)
        switch status {
        case 200...299:
            return .acknowledged
        case 409:
            guard let state = try? JSONDecoder().decode(DeviceServerState.self, from: data) else { return .retry }
            return .serverNewer(state)
        case 404, 405:
            return .unsupported
        case 400:
            return .rejected
        default:
            return .retry
        }
    }
}

/// Backoff between attempts of one report: 1 s doubling to 60 s.
nonisolated enum DeviceStateReportRetryPolicy {
    static let initialDelay: TimeInterval = 1
    static let maximumDelay: TimeInterval = 60

    static func delay(afterAttempt attempt: Int) -> TimeInterval {
        min(initialDelay * pow(2, Double(max(attempt - 1, 0))), maximumDelay)
    }
}

/// Holds the unacknowledged report, persists it, and sends it until Mattone answers 200 or 409 (contract section 3).
@MainActor
final class DeviceStateReporter {
    /// The server's state, to apply: a 409 answer, or a state event that is newer than the pending report.
    var onApplyServerState: ((DeviceServerState) -> Void)?

    private let deviceCode: String
    private let credentials: any DeviceCredentialStoring
    private let store: any DeviceStateReportStoring
    private let api: DeviceStateAPI
    private let sleep: @Sendable (TimeInterval) async -> Void
    private let now: () -> Date
    private var stored: PendingDeviceState?
    /// The playback of a report kept from an earlier launch, handed out once.
    private var restorable: [CelestiCommand]
    private var sendTask: Task<Void, Never>?

    var pending: DeviceStateReport? { stored?.report }

    init(
        deviceCode: String,
        credentials: any DeviceCredentialStoring,
        store: any DeviceStateReportStoring = UserDefaultsDeviceStateReportStore(),
        api: DeviceStateAPI = DeviceStateAPI(),
        now: @escaping () -> Date = Date.init,
        sleep: @escaping @Sendable (TimeInterval) async -> Void = { try? await Task.sleep(for: .seconds($0)) }
    ) {
        self.deviceCode = deviceCode
        self.credentials = credentials
        self.store = store
        self.api = api
        self.now = now
        self.sleep = sleep
        self.stored = store.load()
        self.restorable = stored?.playback ?? []
    }

    /// The viewer changed what plays on the TV itself. Never called for a change that came from the server.
    /// `playback` is the command that plays it, kept so an app restart can play it again (nil when stopped).
    func recordSingle(channelID: String?, playback: CelestiCommand? = nil) {
        record(.single(channelID: channelID, at: now()), playback: playback.map { [$0] } ?? [])
    }

    func record(_ report: DeviceStateReport, playback: [CelestiCommand] = []) {
        restorable = []
        if let pending, pending.describesSamePlayback(as: report) { return }
        let next = PendingDeviceState(report: report, playback: playback)
        stored = next
        store.save(next)
        restartSending()
    }

    /// On a cold start: the commands that play the TV's own unacknowledged choice, to play at once, before and
    /// independent of the server's `state` decision. Returned once; empty when there is nothing to restore. Playing
    /// them is not a new change, so it is not reported.
    func takeRestorablePlayback() -> [CelestiCommand] {
        defer { restorable = [] }
        guard stored != nil else { return [] }
        return restorable
    }

    /// After the command stream (re)connects: try the pending report again at once.
    func flush() {
        guard pending != nil else { return }
        restartSending()
    }

    /// A `state` event: returns whether the TV should apply it.
    func shouldApply(_ state: DeviceServerState) -> Bool {
        switch DeviceStateDecision.resolve(pending: pending, serverUpdatedAt: state.stateUpdatedAt) {
        case .keepLocal:
            stateSyncLog.log("The TV's own change is newer than the server's state; keeping it and reporting again")
            restartSending()
            return false
        case .applyServer:
            if pending != nil {
                stateSyncLog.log("The server's state is newer than the TV's unacknowledged change; dropping the change")
                clearPending()
            }
            return true
        }
    }

    /// Sends the pending report until it is acknowledged, rejected, or superseded. Returns once that is settled.
    func sendPending() async {
        var attempt = 0
        while let report = pending, !Task.isCancelled {
            attempt += 1
            let outcome = await api.send(report, deviceCode: deviceCode, credentials: credentials)
            guard !Task.isCancelled else { return }
            guard pending == report else {
                // A newer change was recorded while this one was in flight; send that one instead.
                attempt = 0
                continue
            }
            switch outcome {
            case .acknowledged:
                clearPending()
                stateSyncLog.log("The TV's own change was acknowledged")
                return
            case .serverNewer(let state):
                stateSyncLog.log("The server's state is newer than the TV's change; applying it")
                clearPending()
                onApplyServerState?(state)
                return
            case .unsupported:
                stateSyncLog.log("The server has no device-state route; the TV's change is not reported")
                clearPending()
                return
            case .rejected:
                stateSyncLog.error("The server refused the TV's change as invalid; it is dropped")
                clearPending()
                return
            case .retry:
                let delay = DeviceStateReportRetryPolicy.delay(afterAttempt: attempt)
                stateSyncLog.warning("Reporting the TV's change failed; retrying in \(delay, privacy: .public)s")
                await sleep(delay)
            }
        }
    }

    private func restartSending() {
        sendTask?.cancel()
        sendTask = Task { [weak self] in
            await self?.sendPending()
        }
    }

    private func clearPending() {
        stored = nil
        restorable = []
        store.clear()
    }
}
