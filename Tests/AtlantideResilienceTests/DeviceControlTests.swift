import Foundation
import Security
import Testing
@testable import AtlantideResilience

private let base = URL(string: "http://localhost:3000")!

private final class MemoryStore: DeviceCredentialStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var stored: DeviceCredential?
    init(_ credential: DeviceCredential? = nil) { stored = credential }
    func load() -> DeviceCredential? { lock.withLock { stored } }
    func save(_ credential: DeviceCredential) throws { lock.withLock { stored = credential } }
    func clear() { lock.withLock { stored = nil } }
}

private actor FakeMattone: ChannelLibraryHTTPClient {
    struct Reply { let status: Int; let body: String }
    private var replies: [String: [Reply]]
    private(set) var requests: [URLRequest] = []

    init(_ replies: [String: [Reply]]) { self.replies = replies }

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        requests.append(request)
        let key = "\(request.httpMethod ?? "GET") \(request.url!.path)"
        guard var queue = replies[key], !queue.isEmpty else { throw URLError(.cannotConnectToHost) }
        let reply = queue.count > 1 ? queue.removeFirst() : queue[0]
        replies[key] = queue
        let response = HTTPURLResponse(url: request.url!, statusCode: reply.status, httpVersion: nil, headerFields: nil)!
        return (Data(reply.body.utf8), response)
    }

    func sent(_ method: String, _ path: String) -> [URLRequest] {
        requests.filter { ($0.httpMethod ?? "GET") == method && $0.url!.path == path }
    }
}

private func ok(_ body: String = "{}", _ status: Int = 201) -> FakeMattone.Reply { .init(status: status, body: body) }
private func body(_ request: URLRequest) -> [String: Any] {
    (try? JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any]) ?? [:]
}
private func bearer(_ request: URLRequest) -> String? { request.value(forHTTPHeaderField: "Authorization") }

private let credential = DeviceCredential(token: "pmp_pat_fixture", expiresAt: "2027-11-28T00:00:00Z")
private let quadState = """
{"id":"device-1","deviceCode":"TV","nickname":"Living room","layoutMode":"quad",
 "activeQuadrants":[{"quadrant":1,"channelId":"c1","channelName":"News","blocked":false}]}
"""

// MARK: pairing

@Test func pairingSecretsUseTheCodeAlphabetAndHashAsMattoneDoes() {
    let secrets = PairingSecrets.generate()
    #expect(secrets.code.count == 8)
    #expect(secrets.code.allSatisfy { PairingSecrets.alphabet.contains($0) })
    #expect(secrets.pollSecret.count == 64)
    #expect(secrets != PairingSecrets.generate())
    // Vectors shared with the Android client.
    #expect(PairingSecrets.sha256Hex("ABCD2345") == "a00d76646eba91b057841554d5c8334f498dc592ed744bce404f21fe271cd36e")
    #expect(PairingSecrets.sha256Hex("000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f")
        == "6c86c6aac5fb24bcf5d9939cb7d7d5645ce39418f449e03b262dd4fa14b4b92b")
}

@MainActor
private func pairingModel(
    _ server: FakeMattone,
    store: MemoryStore,
    sleep: @escaping @Sendable (Double) async throws -> Void = { _ in try await Task.sleep(for: .seconds(3600)) },
    window: ClaimWindow? = nil,
    now: @escaping () -> Date = { Date(timeIntervalSince1970: 1000) }
) -> DevicePairingModel {
    DevicePairingModel(
        deviceCode: "TV",
        api: DevicePairingAPI(baseURL: base.appendingPathComponent("devices"), client: server),
        store: store,
        sleep: sleep,
        makeSecrets: { PairingSecrets(code: "ABCD2345", pollSecret: "secret") },
        window: window ?? ClaimWindow(),
        now: now
    )
}

@Test @MainActor func pairingSendsOnlyHashesThenKeepsTheCollectedCredential() async {
    let server = FakeMattone([
        "POST /devices/pairing": [ok(#"{"expiresAt":"x"}"#, 202)],
        "POST /devices/pairing/claim": [ok("{}", 425), ok(#"{"token":"pmp_pat_new","expiresAt":"2027-01-01T00:00:00Z"}"#)],
    ])
    let store = MemoryStore()
    let model = pairingModel(server, store: store)
    var paired = 0
    model.onPaired = { paired += 1 }

    await model.begin()
    #expect(model.phase == .showing(code: "ABCD2345"))
    let start = body(await server.sent("POST", "/devices/pairing")[0])
    #expect(start["platform"] as? String == "tvos")
    #expect(start["deviceCode"] as? String == "TV")
    #expect(start["codeSha256"] as? String == PairingSecrets.sha256Hex("ABCD2345"))
    #expect(start["pollSecretSha256"] as? String == PairingSecrets.sha256Hex("secret"))
    #expect(!start.values.contains { ($0 as? String) == "ABCD2345" || ($0 as? String) == "secret" })

    await model.claim()
    #expect(model.notice?.contains("Not approved") == true)
    #expect(store.load() == nil)

    await model.claim()
    #expect(model.phase == .paired)
    #expect(store.load()?.token == "pmp_pat_new")
    #expect(paired == 1)
    #expect(body(await server.sent("POST", "/devices/pairing/claim")[1])["pollSecret"] as? String == "secret")
}

@Test @MainActor func theAutomaticClaimsLeaveOneForTheViewer() async throws {
    let server = FakeMattone([
        "POST /devices/pairing": [ok("{}", 202)],
        "POST /devices/pairing/claim": [ok("{}", 425)],
    ])
    let model = pairingModel(server, store: MemoryStore(), sleep: { _ in })
    await model.begin()
    for _ in 0..<500 where await server.sent("POST", "/devices/pairing/claim").count < 4 {
        try await Task.sleep(for: .milliseconds(2))
    }
    try await Task.sleep(for: .milliseconds(20))
    #expect(await server.sent("POST", "/devices/pairing/claim").count == 4)
    await model.claim()
    await model.claim()
    #expect(await server.sent("POST", "/devices/pairing/claim").count == ClaimWindow.limit)
    #expect(model.notice == "Too many tries. Wait a few minutes and press again.")
    #expect(model.phase == .showing(code: "ABCD2345"))
}

@Test @MainActor func theClaimWindowOutlivesACodeAndSlides() async {
    let server = FakeMattone([
        "POST /devices/pairing": [ok("{}", 202)],
        "POST /devices/pairing/claim": [ok("{}", 425)],
    ])
    let window = ClaimWindow()
    final class Clock { var time = Date(timeIntervalSince1970: 0) }
    let clock = Clock()
    let first = pairingModel(server, store: MemoryStore(), window: window, now: { clock.time })
    await first.begin()
    for second in [0.0, 100, 200, 300, 400] {
        clock.time = Date(timeIntervalSince1970: second)
        await first.claim()
    }
    // A new code, on a new visit to the screen: the same device, so the same window.
    let second = pairingModel(server, store: MemoryStore(), window: window, now: { clock.time })
    await second.begin()
    await second.claim()
    #expect(await server.sent("POST", "/devices/pairing/claim").count == 5)
    clock.time = Date(timeIntervalSince1970: 600)
    await second.claim()
    #expect(await server.sent("POST", "/devices/pairing/claim").count == 6)
    #expect(window.left(at: clock.time) == 0)
}

@Test @MainActor func aNarrowedCredentialThatCannotRotateSaysWhichPermissionToAllow() async {
    let server = FakeMattone([
        "GET /devices/whoami": [ok(quadState, 200)],
        "POST /devices/device-1/quad/stop/1": [ok("{}", 403)],
        "POST /devices/me/credential/rotate": [ok("{}", 403)],
    ])
    let model = controls(server, store: MemoryStore(credential))
    await model.refresh()
    #expect(await model.perform(.quadStop(1)) == false)
    #expect(model.notice == "Allow “playback” for this TV in Celesti on the web, under Devices.")
}

// MARK: keychain

private final class Writes: @unchecked Sendable {
    var calls: [String] = []
    var update: OSStatus = errSecSuccess
    var add: OSStatus = errSecSuccess
    var operations: KeychainWrites {
        KeychainWrites(
            update: { [self] _, _ in calls.append("update"); return update },
            add: { [self] _ in calls.append("add"); return add }
        )
    }
}

@Test func theKeychainItemIsWrittenOverAndAddedOnlyWhenMissing() throws {
    let existing = Writes()
    try KeychainDeviceCredentialStore(writes: existing.operations).save(credential)
    #expect(existing.calls == ["update"])

    let missing = Writes()
    missing.update = errSecItemNotFound
    try KeychainDeviceCredentialStore(writes: missing.operations).save(credential)
    #expect(missing.calls == ["update", "add"])

    // A failed write is reported, and nothing was removed to make room for it.
    let failing = Writes()
    failing.update = errSecInteractionNotAllowed
    #expect(throws: DeviceCredentialStoreError.keychain(errSecInteractionNotAllowed)) {
        try KeychainDeviceCredentialStore(writes: failing.operations).save(credential)
    }
    #expect(failing.calls == ["update"])
}

@Test(arguments: [(404, "expired"), (429, "Too many tries"), (500, "cannot be reached")])
@MainActor func aRefusedClaimSaysWhy(status: Int, words: String) async {
    let server = FakeMattone(["POST /devices/pairing": [ok("{}", 202)], "POST /devices/pairing/claim": [ok("{}", status)]])
    let model = pairingModel(server, store: MemoryStore())
    await model.begin()
    await model.claim()
    let said = if case .failed(let message) = model.phase { message } else { model.notice ?? "" }
    #expect(said.contains(words))
}

@Test @MainActor func aRefusedStartShowsNoCode() async {
    let model = pairingModel(FakeMattone(["POST /devices/pairing": [ok("{}", 429)]]), store: MemoryStore())
    await model.begin()
    #expect(model.phase == .failed("Too many pairing attempts. Wait ten minutes and try again."))
}

// MARK: command stream

@Test func theStreamCarriesTheCredentialOnlyWhenThereIsOne() {
    let endpoint = base.appendingPathComponent("sse/events")
    let legacy = CommandStreamAuthorization.request(endpoint: endpoint, deviceCode: "TV", store: MemoryStore())
    #expect(bearer(legacy) == nil)
    #expect(legacy.url?.query == "device_code=TV&state_sync=1")
    #expect(legacy.value(forHTTPHeaderField: "X-Device-ID") == "TV")

    let paired = CommandStreamAuthorization.request(endpoint: endpoint, deviceCode: "TV", store: MemoryStore(credential))
    #expect(bearer(paired) == "Bearer pmp_pat_fixture")
    // The credential is never part of the URL.
    #expect(paired.url == legacy.url)
}

@Test func onlyARefusalOfTheStoredCredentialDropsIt() throws {
    let endpoint = base.appendingPathComponent("sse/events")
    let store = MemoryStore(credential)
    let old = CommandStreamAuthorization.request(endpoint: endpoint, deviceCode: "TV", store: store)
    CommandStreamAuthorization.handle(status: 503, of: old, store: store)
    #expect(store.load() != nil)
    // Paired again since that request was made: the new credential stays.
    try store.save(DeviceCredential(token: "pmp_pat_newer", expiresAt: "x"))
    CommandStreamAuthorization.handle(status: 401, of: old, store: store)
    #expect(store.load()?.token == "pmp_pat_newer")
    let current = CommandStreamAuthorization.request(endpoint: endpoint, deviceCode: "TV", store: store)
    CommandStreamAuthorization.handle(status: 401, of: current, store: store)
    #expect(store.load() == nil)
}

// MARK: controls

@Test func everyControlUsesTheWebConsolesRoute() {
    let cases: [(DeviceControlAction, String?)] = [
        (.setLayout(.quad, from: .single), "devices/d/quad/enable"),
        (.setLayout(.emergency, from: .quad), "devices/d/emergency/enable"),
        (.setLayout(.single, from: .quad), "devices/d/quad/disable"),
        (.setLayout(.single, from: .emergency), "devices/d/emergency/disable"),
        (.setLayout(.single, from: .single), nil),
        (.play(channelID: "c"), "devices/d/play"),
        (.stop, "devices/d/stop"),
        (.quadPlay(channelID: "c", quadrant: 2), "devices/d/quad/play"),
        (.quadStop(2), "devices/d/quad/stop/2"),
        (.quadAudio(3), "devices/d/quad/focus-audio/3"),
        (.emergencyAdd(channelID: "c"), "devices/d/emergency/play"),
        (.emergencyStop(7), "devices/d/emergency/stop/7"),
        (.emergencyAudio(0), "devices/d/emergency/focus-audio/0"),
        (.emergencyUnblock(5), "devices/d/emergency/unblock/5"),
        (.addToGroup(groupID: "g", channelID: "c"), "channel-groups/g/channels/c"),
    ]
    for (action, path) in cases {
        #expect(action.path(deviceID: "d")?.path == path)
    }
    #expect(DeviceControlAction.setLayout(.single, from: .emergency).permission == "emergency mode")
    #expect(DeviceControlAction.setLayout(.single, from: .quad).permission == "quad layout")
}

@MainActor
private func controls(_ server: FakeMattone, store: MemoryStore) -> DeviceControlModel {
    DeviceControlModel(
        deviceCode: "TV",
        api: DeviceControlAPI(baseURL: base, client: server),
        pairing: DevicePairingAPI(baseURL: base.appendingPathComponent("devices"), client: server),
        store: store
    )
}

@Test @MainActor func aControlActsWithTheCredentialAndReadsTheServersStateBack() async {
    let server = FakeMattone([
        "GET /devices/whoami": [ok(quadState, 200)],
        "POST /devices/device-1/quad/play": [ok()],
    ])
    let model = controls(server, store: MemoryStore(credential))
    await model.refresh()
    #expect(model.state?.layout == .quad)
    #expect(model.state?.slot(1)?.channelName == "News")
    #expect(model.state?.slot(0) == nil)

    #expect(await model.perform(.quadPlay(channelID: "c2", quadrant: 0)))
    let sent = await server.sent("POST", "/devices/device-1/quad/play")[0]
    #expect(bearer(sent) == "Bearer pmp_pat_fixture")
    #expect(body(sent)["channelId"] as? String == "c2")
    #expect(body(sent)["quadrant"] as? Int == 0)
    #expect(await server.sent("GET", "/devices/whoami").count == 2)
    #expect(bearer(await server.sent("GET", "/devices/whoami")[0]) == nil)
}

@Test @MainActor func aNewlyGrantedPermissionIsCollectedAndTheControlRetried() async {
    let server = FakeMattone([
        "GET /devices/whoami": [ok(quadState, 200)],
        "POST /devices/device-1/emergency/enable": [ok("{}", 403), ok()],
        "POST /devices/me/credential/rotate": [ok(#"{"token":"pmp_pat_wider","expiresAt":"x"}"#)],
    ])
    let store = MemoryStore(credential)
    let model = controls(server, store: store)
    await model.refresh()
    #expect(await model.perform(.setLayout(.emergency, from: .quad)))
    #expect(store.load()?.token == "pmp_pat_wider")
    let attempts = await server.sent("POST", "/devices/device-1/emergency/enable")
    #expect(attempts.map(bearer) == ["Bearer pmp_pat_fixture", "Bearer pmp_pat_wider"])
}

@Test(arguments: [409, 501])
@MainActor func aPermissionNotGrantedSaysWhichToAllow(rotation: Int) async {
    let server = FakeMattone([
        "GET /devices/whoami": [ok(quadState, 200)],
        "POST /devices/device-1/quad/stop/1": [ok("{}", 403)],
        "POST /devices/me/credential/rotate": [ok("{}", rotation)],
    ])
    let store = MemoryStore(credential)
    let model = controls(server, store: store)
    await model.refresh()
    #expect(await model.perform(.quadStop(1)) == false)
    #expect(model.notice == "Allow “quad layout” for this TV in Celesti on the web, under Devices.")
    #expect(store.load() == credential)
    #expect(await server.sent("POST", "/devices/device-1/quad/stop/1").count == 1)
}

@Test @MainActor func aRevokedCredentialIsDroppedAndSaid() async {
    let server = FakeMattone(["GET /devices/whoami": [ok(quadState, 200)], "POST /devices/device-1/stop": [ok("{}", 401)]])
    let store = MemoryStore(credential)
    let model = controls(server, store: store)
    await model.refresh()
    #expect(await model.perform(.stop) == false)
    #expect(store.load() == nil)
    #expect(!model.isPaired)
    #expect(model.notice == "This TV's access was removed. Pair it again.")
}

@Test @MainActor func mattonesRefusalIsShownAndAnUnpairedTVSendsNothing() async {
    let server = FakeMattone([
        "GET /devices/whoami": [ok(quadState, 200)],
        "POST /channel-groups/g/channels/c": [ok(#"{"message":"Channel already in group"}"#, 409)],
    ])
    let model = controls(server, store: MemoryStore(credential))
    await model.refresh()
    #expect(await model.perform(.addToGroup(groupID: "g", channelID: "c")) == false)
    #expect(model.notice == "Channel already in group")

    let unpaired = controls(server, store: MemoryStore())
    await unpaired.refresh()
    #expect(!unpaired.isPaired)
    #expect(await unpaired.perform(.stop) == false)
    #expect(unpaired.notice == "Pair this TV first.")
    #expect(await server.sent("POST", "/devices/device-1/stop").isEmpty)
}

// MARK: pairing on the registration screen

@MainActor
private func enrollment(
    _ server: FakeMattone,
    store: MemoryStore,
    window: ClaimWindow? = nil,
    sleep: @escaping @Sendable (Double) async throws -> Void = { seconds in
        // A code's lifetime never passes in a test; the short waits between claims pass at once.
        if seconds >= EnrollmentPairing.retrySeconds { try await Task.sleep(for: .seconds(3600)) }
    }
) -> EnrollmentPairing {
    EnrollmentPairing(
        deviceCode: "TV",
        api: DevicePairingAPI(baseURL: base.appendingPathComponent("devices"), client: server),
        store: store,
        sleep: sleep,
        makeSecrets: { PairingSecrets(code: "ABCD2345", pollSecret: "secret") },
        window: window ?? ClaimWindow(),
        now: { Date(timeIntervalSince1970: 1000) }
    )
}

@MainActor
private func untilShown(_ model: EnrollmentPairing) async throws {
    for _ in 0..<500 where model.code == nil { try await Task.sleep(for: .milliseconds(2)) }
}

@Test @MainActor func anUnregisteredTVShowsACodeAndClaimsOnlyOnceRegistered() async throws {
    let server = FakeMattone([
        "POST /devices/pairing": [ok("{}", 202)],
        "POST /devices/pairing/claim": [ok("{}", 425), ok(#"{"token":"pmp_pat_new","expiresAt":"x"}"#)],
    ])
    let store = MemoryStore()
    let model = enrollment(server, store: store)
    model.offer()
    model.offer()
    try await untilShown(model)
    #expect(model.displayCode == "ABCD-2345")
    #expect(await server.sent("POST", "/devices/pairing").count == 1)
    #expect(await server.sent("POST", "/devices/pairing/claim").isEmpty)

    #expect(await model.collect())
    #expect(store.load()?.token == "pmp_pat_new")
    #expect(model.code == nil)
    #expect(await server.sent("POST", "/devices/pairing/claim").count == 2)
}

@Test @MainActor func aTVAddedByItsDeviceCodeAloneStaysAsItIs() async throws {
    let server = FakeMattone(["POST /devices/pairing": [ok("{}", 202)], "POST /devices/pairing/claim": [ok("{}", 425)]])
    let store = MemoryStore()
    let model = enrollment(server, store: store)
    model.offer()
    try await untilShown(model)
    #expect(await model.collect() == false)
    #expect(store.load() == nil)
    #expect(await server.sent("POST", "/devices/pairing/claim").count == EnrollmentPairing.claimDelays.count)
}

@Test @MainActor func aTVAlreadyRegisteredAtStartAsksForNothing() async {
    let server = FakeMattone([:])
    #expect(await enrollment(server, store: MemoryStore()).collect() == false)
    #expect(await server.requests.isEmpty)
}

@Test @MainActor func theCodeIsRenewedAndAFailedStartShowsNone() async throws {
    let server = FakeMattone([
        "POST /devices/pairing": [ok("{}", 202), ok("{}", 202), ok("{}", 429)],
        "GET /devices/whoami": [ok("{}", 404)],
    ])
    final class Waits: @unchecked Sendable { var seen: [Double] = [] }
    let waits = Waits()
    let model = enrollment(server, store: MemoryStore(), sleep: { seconds in
        waits.seen.append(seconds)
        if waits.seen.count >= 3 { try await Task.sleep(for: .seconds(3600)) }
    })
    model.offer()
    for _ in 0..<500 where waits.seen.count < 3 { try await Task.sleep(for: .milliseconds(2)) }
    #expect(waits.seen == [EnrollmentPairing.codeSeconds, EnrollmentPairing.codeSeconds, EnrollmentPairing.retrySeconds])
    #expect(model.code == nil)
    #expect(await server.sent("POST", "/devices/pairing").count == 3)
    model.stop()
}

@Test @MainActor func collectingStaysInsideTheDevicesClaimWindow() async throws {
    let server = FakeMattone(["POST /devices/pairing": [ok("{}", 202)], "POST /devices/pairing/claim": [ok("{}", 425)]])
    let window = ClaimWindow()
    for _ in 0..<4 { window.record(at: Date(timeIntervalSince1970: 900)) }
    let model = enrollment(server, store: MemoryStore(), window: window)
    model.offer()
    try await untilShown(model)
    #expect(await model.collect() == false)
    #expect(await server.sent("POST", "/devices/pairing/claim").count == 1)
}

@Test @MainActor func aShownCodeIsNotReplacedOnceTheTVMayHaveBeenApproved() async throws {
    // Registered when the renewal comes round: the owner has just approved.
    let server = FakeMattone(["POST /devices/pairing": [ok("{}", 202)], "GET /devices/whoami": [ok("{}", 200)]])
    final class Waits: @unchecked Sendable { var seen: [Double] = [] }
    let waits = Waits()
    let model = enrollment(server, store: MemoryStore(), sleep: { seconds in
        waits.seen.append(seconds)
        if waits.seen.count >= 3 { try await Task.sleep(for: .seconds(3600)) }
    })
    model.offer()
    for _ in 0..<500 where waits.seen.count < 3 { try await Task.sleep(for: .milliseconds(2)) }
    #expect(waits.seen == [EnrollmentPairing.codeSeconds, EnrollmentPairing.recheckSeconds, EnrollmentPairing.recheckSeconds])
    #expect(model.code == "ABCD2345")
    #expect(await server.sent("POST", "/devices/pairing").count == 1)
    model.stop()
}
