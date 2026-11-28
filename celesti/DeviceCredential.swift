import Combine
import CryptoKit
import Foundation
import Security

/// The TV's own credential (gaulatti/mattone#23): a bearer token the owner grants from the web console.
/// It is kept in the keychain and never logged.
nonisolated struct DeviceCredential: Codable, Equatable, Sendable {
    let token: String
    let expiresAt: String
}

nonisolated protocol DeviceCredentialStoring: Sendable {
    func load() -> DeviceCredential?
    func save(_ credential: DeviceCredential) throws
    func clear()
}

nonisolated extension DeviceCredentialStoring {
    /// Sends the credential when there is one; without it the request is what it always was.
    func authorize(_ request: inout URLRequest) {
        guard let credential = load() else { return }
        request.setValue("Bearer \(credential.token)", forHTTPHeaderField: "Authorization")
    }
}

nonisolated enum DeviceCredentialStoreError: Error, Equatable {
    case keychain(OSStatus)
}

/// The two keychain writes the store makes, so tests can make them fail.
nonisolated struct KeychainWrites: Sendable {
    var update: @Sendable (CFDictionary, CFDictionary) -> OSStatus = { SecItemUpdate($0, $1) }
    var add: @Sendable (CFDictionary) -> OSStatus = { SecItemAdd($0, nil) }
}

nonisolated struct KeychainDeviceCredentialStore: DeviceCredentialStoring {
    private let service = "com.gaulatti.celesti.device-credential"
    private let writes: KeychainWrites

    init(writes: KeychainWrites = KeychainWrites()) {
        self.writes = writes
    }

    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service]
    }

    func load() -> DeviceCredential? {
        var search = query
        search[kSecReturnData as String] = true
        search[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(search as CFDictionary, &item) == errSecSuccess, let data = item as? Data else {
            return nil
        }
        return try? JSONDecoder().decode(DeviceCredential.self, from: data)
    }

    func save(_ credential: DeviceCredential) throws {
        let attributes: [String: Any] = [
            kSecValueData as String: try JSONEncoder().encode(credential),
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        // Written over the old item, never deleted first: after a rotation the old token is already refused, and a
        // failed write must not leave the TV with neither.
        var status = writes.update(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            status = writes.add(query.merging(attributes) { _, new in new } as CFDictionary)
        }
        guard status == errSecSuccess else { throw DeviceCredentialStoreError.keychain(status) }
    }

    func clear() {
        SecItemDelete(query as CFDictionary)
    }
}

/// What the TV shows and what it keeps to itself while pairing. Mattone only ever receives their hashes.
nonisolated struct PairingSecrets: Equatable, Sendable {
    static let alphabet = Array("23456789ABCDEFGHJKMNPQRSTUVWXYZ")
    static let codeLength = 8

    let code: String
    let pollSecret: String

    static func generate() -> PairingSecrets {
        var random = SystemRandomNumberGenerator()
        let code = String((0..<codeLength).map { _ in alphabet.randomElement(using: &random)! })
        let secret = (0..<32).map { _ in String(format: "%02x", UInt8.random(in: .min ... .max, using: &random)) }
        return PairingSecrets(code: code, pollSecret: secret.joined())
    }

    static func sha256Hex(_ value: String) -> String {
        SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

nonisolated enum PairingClaim: Equatable, Sendable {
    case claimed(DeviceCredential)
    case pending
    /// Expired, collected already, or never started: the TV starts again with a new code.
    case gone
    case rateLimited
}

nonisolated enum CredentialRotation: Equatable, Sendable {
    case rotated(DeviceCredential)
    case unchanged
    case revoked
}

/// Pairing and rotation against Mattone's device-credential routes.
nonisolated struct DevicePairingAPI: Sendable {
    private let baseURL: URL
    private let client: any ChannelLibraryHTTPClient

    init(
        baseURL: URL = CelestiAPIConfiguration.endpoint("devices"),
        client: any ChannelLibraryHTTPClient = URLSessionChannelLibraryHTTPClient()
    ) {
        self.baseURL = baseURL
        self.client = client
    }

    func start(deviceCode: String, secrets: PairingSecrets) async throws {
        let (status, _) = try await post("pairing", body: [
            "deviceCode": deviceCode,
            "platform": "tvos",
            "codeSha256": PairingSecrets.sha256Hex(secrets.code),
            "pollSecretSha256": PairingSecrets.sha256Hex(secrets.pollSecret),
        ])
        if status == 429 { throw DeviceControlError.rejected("Too many pairing attempts. Wait ten minutes and try again.") }
        guard status == 202 else { throw DeviceControlError.unavailable }
    }

    func claim(deviceCode: String, secrets: PairingSecrets) async throws -> PairingClaim {
        let (status, data) = try await post("pairing/claim", body: [
            "deviceCode": deviceCode,
            "pollSecret": secrets.pollSecret,
        ])
        switch status {
        case 200, 201: return .claimed(try JSONDecoder().decode(DeviceCredential.self, from: data))
        case 425: return .pending
        case 404: return .gone
        case 429: return .rateLimited
        default: throw DeviceControlError.unavailable
        }
    }

    /// Collects the successor after the owner changes permissions, or near expiry. `409` (not due) and `501`
    /// (Pompeii cannot rotate yet) leave the credential as it is.
    func rotate(_ credential: DeviceCredential) async throws -> CredentialRotation {
        let (status, data) = try await post("me/credential/rotate", body: [:], bearer: credential.token)
        switch status {
        case 200, 201: return .rotated(try JSONDecoder().decode(DeviceCredential.self, from: data))
        case 409, 501: return .unchanged
        case 401: return .revoked
        // Rotating needs playback: a credential the owner narrowed below it cannot collect anything.
        case 403: throw DeviceControlError.rejected("Allow “playback” for this TV in Celesti on the web, under Devices.")
        default: throw DeviceControlError.unavailable
        }
    }

    private func post(_ path: String, body: [String: String], bearer: String? = nil) async throws -> (Int, Data) {
        var request = URLRequest(url: baseURL.appendingPathComponent(path))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(body)
        if let bearer { request.setValue("Bearer \(bearer)", forHTTPHeaderField: "Authorization") }
        let (data, response) = try await client.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw DeviceControlError.unavailable }
        return (http.statusCode, data)
    }
}

/// Mattone counts claims per device over a sliding ten minutes, whatever code is on screen, so the count outlives
/// each code and each visit to the screen.
@MainActor
final class ClaimWindow {
    static let shared = ClaimWindow()
    static let limit = 5
    static let seconds: TimeInterval = 600

    private var claims: [Date] = []

    func left(at now: Date) -> Int {
        claims.removeAll { now.timeIntervalSince($0) >= Self.seconds }
        return max(0, Self.limit - claims.count)
    }

    func record(at now: Date) {
        claims.append(now)
    }
}

/// Pairing as the screen sees it. Mattone allows five claims per device in ten minutes, so the TV does not poll
/// freely: it looks a few times on its own and when the viewer says the code was entered.
@MainActor
final class DevicePairingModel: ObservableObject {
    enum Phase: Equatable {
        case idle
        case showing(code: String)
        case paired
        case failed(String)
    }

    /// Seconds after the code appears; one claim is left for the viewer's own press.
    static let automaticClaimDelays: [Double] = [45, 150, 300, 540]

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var notice: String?

    private let deviceCode: String
    private let api: DevicePairingAPI
    private let store: any DeviceCredentialStoring
    private let sleep: @Sendable (Double) async throws -> Void
    private let makeSecrets: @Sendable () -> PairingSecrets
    private let window: ClaimWindow
    private let now: () -> Date
    private var secrets: PairingSecrets?
    private var watcher: Task<Void, Never>?
    var onPaired: () -> Void = {}

    init(
        deviceCode: String,
        api: DevicePairingAPI = DevicePairingAPI(),
        store: any DeviceCredentialStoring,
        sleep: @escaping @Sendable (Double) async throws -> Void = { try await Task.sleep(for: .seconds($0)) },
        makeSecrets: @escaping @Sendable () -> PairingSecrets = { PairingSecrets.generate() },
        window: ClaimWindow? = nil,
        now: @escaping () -> Date = { Date() }
    ) {
        self.deviceCode = deviceCode
        self.api = api
        self.store = store
        self.sleep = sleep
        self.makeSecrets = makeSecrets
        self.window = window ?? .shared
        self.now = now
    }

    func begin() async {
        cancel()
        let secrets = makeSecrets()
        notice = nil
        do {
            try await api.start(deviceCode: deviceCode, secrets: secrets)
        } catch {
            phase = .failed(DeviceControlError.message(for: error))
            return
        }
        self.secrets = secrets
        phase = .showing(code: secrets.code)
        watcher = Task { [weak self] in
            var elapsed = 0.0
            for delay in Self.automaticClaimDelays {
                guard let self else { return }
                do { try await self.sleep(delay - elapsed) } catch { return }
                elapsed = delay
                guard !Task.isCancelled else { return }
                // The viewer's press keeps one claim of the window; a later turn may find room again.
                guard self.window.left(at: self.now()) > 1 else { continue }
                await self.claim()
            }
        }
    }

    func claim() async {
        guard let secrets, case .showing = phase else { return }
        guard window.left(at: now()) > 0 else {
            notice = "Too many tries. Wait a few minutes and press again."
            return
        }
        window.record(at: now())
        do {
            switch try await api.claim(deviceCode: deviceCode, secrets: secrets) {
            case .claimed(let credential):
                try store.save(credential)
                self.secrets = nil
                phase = .paired
                notice = nil
                watcher?.cancel()
                onPaired()
            case .pending:
                notice = "Not approved yet. Enter the code in Celesti on the web."
            case .gone:
                self.secrets = nil
                phase = .failed("This code has expired. Get a new one.")
            case .rateLimited:
                // A refused claim does not count at Mattone: the code stays, and a later try can still collect it.
                notice = "Too many tries. Wait a few minutes and press again."
            }
        } catch {
            notice = DeviceControlError.message(for: error)
        }
    }

    func cancel() {
        watcher?.cancel()
        watcher = nil
        secrets = nil
        phase = .idle
    }
}

/// The command stream's request. With a credential the server takes the device from it; without one the request
/// is the one the app has always sent (gaulatti/mattone#24).
nonisolated enum CommandStreamAuthorization {
    static func request(endpoint: URL, deviceCode: String, store: any DeviceCredentialStoring) -> URLRequest {
        var components = URLComponents(url: endpoint, resolvingAgainstBaseURL: false)!
        components.queryItems = [URLQueryItem(name: "device_code", value: deviceCode)]
        var request = URLRequest(url: components.url!)
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        request.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
        request.setValue("keep-alive", forHTTPHeaderField: "Connection")
        request.setValue(deviceCode, forHTTPHeaderField: "X-Device-ID")
        store.authorize(&request)
        return request
    }

    /// A `401` answers a credential that was revoked: it is dropped, so the next connection is made without it and
    /// the TV keeps receiving commands.
    static func handle(status: Int, of request: URLRequest, store: any DeviceCredentialStoring) {
        guard status == 401, let sent = request.value(forHTTPHeaderField: "Authorization"),
              let current = store.load(), sent == "Bearer \(current.token)" else { return }
        store.clear()
    }
}
