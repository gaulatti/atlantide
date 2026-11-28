import Combine
import Foundation

/// What `GET /devices/whoami` says about this television: the server's state, which every control reads back after it
/// acts, so nothing here exists only on the client.
nonisolated struct DeviceState: Decodable, Equatable, Sendable {
    struct Slot: Decodable, Equatable, Sendable {
        let quadrant: Int
        let channelId: String
        let channelName: String?
        let blocked: Bool?
    }

    let id: String
    let nickname: String?
    let layoutMode: String
    let activeQuadrants: [Slot]?

    var layout: LayoutChoice { LayoutChoice(rawValue: layoutMode) ?? .single }
    func slot(_ position: Int) -> Slot? { activeQuadrants?.first { $0.quadrant == position } }
}

nonisolated enum LayoutChoice: String, CaseIterable, Sendable {
    case single
    case quad
    case emergency

    var positions: Range<Int> {
        switch self {
        case .single: 0..<0
        case .quad: 0..<4
        case .emergency: 0..<8
        }
    }
}

/// One control, as Mattone's own route (the web console's), with the permission it needs.
nonisolated enum DeviceControlAction: Equatable, Sendable {
    case setLayout(LayoutChoice, from: LayoutChoice)
    case play(channelID: String)
    case stop
    case quadPlay(channelID: String, quadrant: Int)
    case quadStop(Int)
    case quadAudio(Int)
    case emergencyAdd(channelID: String)
    case emergencyStop(Int)
    case emergencyAudio(Int)
    case emergencyUnblock(Int)
    case addToGroup(groupID: String, channelID: String)

    /// The permission the owner grants on the web for this control.
    var permission: String {
        switch self {
        case .play, .stop: "playback"
        case .quadPlay, .quadStop, .quadAudio: "quad layout"
        case .emergencyAdd, .emergencyStop, .emergencyAudio, .emergencyUnblock: "emergency mode"
        case .setLayout(let to, let from): to == .emergency || (to == .single && from == .emergency) ? "emergency mode" : "quad layout"
        case .addToGroup: "channel groups"
        }
    }

    /// nil when there is nothing to ask for (single to single).
    func path(deviceID: String) -> (path: String, body: [String: Any])? {
        let device = "devices/\(deviceID)"
        switch self {
        case .setLayout(let to, let from):
            switch to {
            case .quad: return ("\(device)/quad/enable", [:])
            case .emergency: return ("\(device)/emergency/enable", [:])
            case .single:
                switch from {
                case .quad: return ("\(device)/quad/disable", [:])
                case .emergency: return ("\(device)/emergency/disable", [:])
                case .single: return nil
                }
            }
        case .play(let channelID): return ("\(device)/play", ["channelId": channelID])
        case .stop: return ("\(device)/stop", [:])
        case .quadPlay(let channelID, let quadrant): return ("\(device)/quad/play", ["channelId": channelID, "quadrant": quadrant])
        case .quadStop(let quadrant): return ("\(device)/quad/stop/\(quadrant)", [:])
        case .quadAudio(let quadrant): return ("\(device)/quad/focus-audio/\(quadrant)", [:])
        case .emergencyAdd(let channelID): return ("\(device)/emergency/play", ["channelId": channelID])
        case .emergencyStop(let slot): return ("\(device)/emergency/stop/\(slot)", [:])
        case .emergencyAudio(let slot): return ("\(device)/emergency/focus-audio/\(slot)", [:])
        case .emergencyUnblock(let slot): return ("\(device)/emergency/unblock/\(slot)", [:])
        case .addToGroup(let groupID, let channelID): return ("channel-groups/\(groupID)/channels/\(channelID)", [:])
        }
    }
}

nonisolated enum DeviceControlError: Error, Equatable {
    case notPaired
    case unauthorized
    case forbidden
    case rejected(String)
    case unavailable

    static func message(for error: Error) -> String {
        switch error as? DeviceControlError {
        case .notPaired: "Pair this TV first."
        case .unauthorized: "This TV's access was removed. Pair it again."
        case .forbidden: "This TV is not allowed to do that."
        case .rejected(let message): message
        case .unavailable, nil: "Celesti cannot be reached. Try again."
        }
    }
}

nonisolated struct DeviceControlAPI: Sendable {
    private let baseURL: URL
    private let client: any ChannelLibraryHTTPClient

    init(
        baseURL: URL = CelestiAPIConfiguration.baseURL,
        client: any ChannelLibraryHTTPClient = URLSessionChannelLibraryHTTPClient()
    ) {
        self.baseURL = baseURL
        self.client = client
    }

    func state(deviceCode: String) async throws -> DeviceState {
        var request = URLRequest(url: url("devices/whoami"))
        request.setValue(deviceCode, forHTTPHeaderField: "X-Device-ID")
        let data = try await send(request)
        return try JSONDecoder().decode(DeviceState.self, from: data)
    }

    func perform(_ action: DeviceControlAction, deviceID: String, credential: DeviceCredential) async throws {
        guard let target = action.path(deviceID: deviceID) else { return }
        var request = URLRequest(url: url(target.path))
        request.httpMethod = "POST"
        request.setValue("Bearer \(credential.token)", forHTTPHeaderField: "Authorization")
        if !target.body.isEmpty {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: target.body, options: [.sortedKeys])
        }
        _ = try await send(request)
    }

    private func url(_ path: String) -> URL {
        path.split(separator: "/").reduce(baseURL) { $0.appendingPathComponent(String($1)) }
    }

    private func send(_ request: URLRequest) async throws -> Data {
        let (data, response) = try await client.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw DeviceControlError.unavailable }
        switch http.statusCode {
        case 200...299: return data
        case 401: throw DeviceControlError.unauthorized
        case 403: throw DeviceControlError.forbidden
        case 400, 404, 409: throw DeviceControlError.rejected(Self.message(in: data) ?? "Celesti refused that.")
        default: throw DeviceControlError.unavailable
        }
    }

    /// Mattone's own words for a refused request ("Channel already in group").
    static func message(in data: Data) -> String? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        if let message = object["message"] as? String { return message }
        return (object["message"] as? [String])?.first
    }
}

/// The controls screen: the server's state, and one action at a time.
@MainActor
final class DeviceControlModel: ObservableObject {
    @Published private(set) var state: DeviceState?
    @Published private(set) var busy = false
    @Published private(set) var notice: String?
    @Published private(set) var isPaired: Bool

    private let deviceCode: String
    private let api: DeviceControlAPI
    private let pairing: DevicePairingAPI
    private let store: any DeviceCredentialStoring

    init(
        deviceCode: String,
        api: DeviceControlAPI = DeviceControlAPI(),
        pairing: DevicePairingAPI = DevicePairingAPI(),
        store: any DeviceCredentialStoring
    ) {
        self.deviceCode = deviceCode
        self.api = api
        self.pairing = pairing
        self.store = store
        self.isPaired = store.load() != nil
    }

    func refresh() async {
        isPaired = store.load() != nil
        do {
            state = try await api.state(deviceCode: deviceCode)
        } catch {
            notice = DeviceControlError.message(for: error)
        }
    }

    @discardableResult
    func perform(_ action: DeviceControlAction) async -> Bool {
        guard !busy else { return false }
        busy = true
        defer { busy = false }
        notice = nil
        do {
            try await attempt(action)
            await refresh()
            return true
        } catch DeviceControlError.unauthorized {
            store.clear()
            isPaired = false
            notice = DeviceControlError.message(for: DeviceControlError.unauthorized)
        } catch DeviceControlError.forbidden {
            notice = "Allow “\(action.permission)” for this TV in Celesti on the web, under Devices."
        } catch {
            notice = DeviceControlError.message(for: error)
        }
        return false
    }

    /// A refusal can mean the owner has just granted the permission: the wider credential is collected by rotating,
    /// and the action is tried once more.
    private func attempt(_ action: DeviceControlAction) async throws {
        guard let state, let credential = store.load() else { throw DeviceControlError.notPaired }
        do {
            try await api.perform(action, deviceID: state.id, credential: credential)
        } catch DeviceControlError.forbidden {
            guard case .rotated(let successor) = try await pairing.rotate(credential) else {
                throw DeviceControlError.forbidden
            }
            try store.save(successor)
            try await api.perform(action, deviceID: state.id, credential: successor)
        }
    }
}
