import Foundation
import Testing
@testable import AtlantideResilience

// Pinned contract: celesti-device-state-contract v1 (state event, PUT /devices/me/state).

private let endpoint = URL(string: "http://localhost:3000/devices/me/state")!

private final class MemoryCredentials: DeviceCredentialStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var stored: DeviceCredential?
    init(_ credential: DeviceCredential? = nil) { stored = credential }
    func load() -> DeviceCredential? { lock.withLock { stored } }
    func save(_ credential: DeviceCredential) throws { lock.withLock { stored = credential } }
    func clear() { lock.withLock { stored = nil } }
}

private final class MemoryReportStore: DeviceStateReportStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var stored: PendingDeviceState?
    init(_ report: DeviceStateReport? = nil, playback: [CelestiCommand] = []) {
        stored = report.map { PendingDeviceState(report: $0, playback: playback) }
    }
    func load() -> PendingDeviceState? { lock.withLock { stored } }
    func save(_ pending: PendingDeviceState) { lock.withLock { stored = pending } }
    func clear() { lock.withLock { stored = nil } }
}

private actor FakeStateServer: ChannelLibraryHTTPClient {
    struct Reply { let status: Int; let body: String }
    private var replies: [Reply?]
    private(set) var requests: [URLRequest] = []

    /// A nil reply is a request that gets no answer.
    init(_ replies: [Reply?]) { self.replies = replies }

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        requests.append(request)
        let reply = replies.count > 1 ? replies.removeFirst() : replies[0]
        guard let reply else { throw URLError(.notConnectedToInternet) }
        let response = HTTPURLResponse(url: request.url!, statusCode: reply.status, httpVersion: nil, headerFields: nil)!
        return (Data(reply.body.utf8), response)
    }
}

private func reply(_ status: Int, _ body: String = "{}") -> FakeStateServer.Reply? { .init(status: status, body: body) }
private func instant(_ string: String) -> Date { DeviceStateInstant.date(string)! }
private func json(_ data: Data) -> [String: Any] {
    (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
}

private let serverStateBody = """
{"layoutMode":"single","activeChannelId":"server-channel","activeQuadrants":[],
 "stateUpdatedAt":"2026-12-25T00:00:10.000Z",
 "commands":[{"type":"m3u","url":"https://example.test/s.m3u8","name":"Server","channelId":"server-channel","layoutMode":"single"}]}
"""

@MainActor
private func reporter(
    _ server: FakeStateServer,
    store: MemoryReportStore = MemoryReportStore(),
    credentials: MemoryCredentials = MemoryCredentials(),
    now: Date = instant("2026-12-25T00:00:20.000Z"),
    sleep: @escaping @Sendable (TimeInterval) async -> Void = { _ in }
) -> DeviceStateReporter {
    DeviceStateReporter(
        deviceCode: "TV",
        credentials: credentials,
        store: store,
        api: DeviceStateAPI(endpoint: endpoint, client: server),
        now: { now },
        sleep: sleep
    )
}

// MARK: state event

@Test func theStateEventIsDecodedWithItsCommands() throws {
    let event = """
    {"type":"state","layoutMode":"quad","activeChannelId":null,
     "activeQuadrants":[{"quadrant":0,"channelId":"a","blocked":false},{"quadrant":3,"channelId":"b"}],
     "stateUpdatedAt":"2026-12-25T00:00:00.000Z",
     "commands":[{"type":"m3u","url":"https://example.test/a.m3u8","name":"A","channelId":"a","quadrant":0,"layoutMode":"quad","medium":"television"}]}
    """
    guard case .state(let state)? = CommandStreamEvent.decode(Data(event.utf8)) else {
        Issue.record("not a state event")
        return
    }
    #expect(state.layout == .quad)
    #expect(state.activeChannelId == nil)
    #expect(state.activeQuadrants == [
        .init(quadrant: 0, channelId: "a", blocked: false),
        .init(quadrant: 3, channelId: "b", blocked: nil),
    ])
    #expect(state.stateUpdatedAt == Date(timeIntervalSince1970: 1_798_156_800))
    #expect(state.commands.count == 1)
    #expect(state.commands[0].type == "m3u")
    #expect(state.commands[0].quadrant == 0)
    #expect(state.commands[0].medium == .television)
}

@Test func aStateEventWithoutATimeOrCommandsStillDecodes() throws {
    let event = #"{"type":"state","layoutMode":"single","activeChannelId":null,"activeQuadrants":[],"stateUpdatedAt":null}"#
    guard case .state(let state)? = CommandStreamEvent.decode(Data(event.utf8)) else {
        Issue.record("not a state event")
        return
    }
    #expect(state.stateUpdatedAt == nil)
    #expect(state.commands.isEmpty)
}

@Test func otherEventsStayCommandsAsBefore() {
    let m3u = #"{"type":"m3u","url":"https://example.test/s.m3u8","channelId":"c"}"#
    #expect(CommandStreamEvent.decode(Data(m3u.utf8)) == .command(CelestiCommand(type: "m3u", url: "https://example.test/s.m3u8", channelId: "c")))
    #expect(CommandStreamEvent.decode(Data(#"{"type":"connected"}"#.utf8)) == .command(CelestiCommand(type: "connected")))
    #expect(CommandStreamEvent.decode(Data("not json".utf8)) == nil)
    // A state event the TV cannot read is consumed and ignored, not applied.
    let broken = #"{"type":"state","layoutMode":"single","stateUpdatedAt":"yesterday"}"#
    #expect(CommandStreamEvent.decode(Data(broken.utf8)) == .command(CelestiCommand(type: "state", layoutMode: "single")))
}

// MARK: decision rule

@Test func aNewerLocalChangeIsKeptAndAnOlderOneGivesWay() {
    let server = instant("2026-12-25T00:00:10.000Z")
    let newer = DeviceStateReport.single(channelID: "local", at: instant("2026-12-25T00:00:11.000Z"))
    let older = DeviceStateReport.single(channelID: "local", at: instant("2026-12-25T00:00:09.000Z"))
    let same = DeviceStateReport.single(channelID: "local", at: server)
    #expect(DeviceStateDecision.resolve(pending: newer, serverUpdatedAt: server) == .keepLocal)
    #expect(DeviceStateDecision.resolve(pending: older, serverUpdatedAt: server) == .applyServer)
    // Equal is not later: the server already stored this change.
    #expect(DeviceStateDecision.resolve(pending: same, serverUpdatedAt: server) == .applyServer)
    #expect(DeviceStateDecision.resolve(pending: older, serverUpdatedAt: nil) == .keepLocal)
    #expect(DeviceStateDecision.resolve(pending: nil, serverUpdatedAt: server) == .applyServer)
    #expect(DeviceStateDecision.resolve(pending: nil, serverUpdatedAt: nil) == .applyServer)
}

@Test @MainActor func aStateEventOlderThanThePendingChangeIsNotAppliedAndTheChangeIsSentAgain() async {
    let store = MemoryReportStore(.single(channelID: "local", at: instant("2026-12-25T00:00:11.000Z")))
    let server = FakeStateServer([reply(200)])
    let sut = reporter(server, store: store)
    let state = try! JSONDecoder().decode(DeviceServerState.self, from: Data(serverStateBody.utf8))
    #expect(sut.shouldApply(state) == false)
    await sut.sendPending()
    #expect(await server.requests.count >= 1)
    #expect(store.load() == nil)
}

@Test @MainActor func aStateEventNewerThanThePendingChangeIsAppliedAndTheChangeDropped() async {
    let store = MemoryReportStore(.single(channelID: "local", at: instant("2026-12-25T00:00:05.000Z")))
    let server = FakeStateServer([reply(200)])
    let sut = reporter(server, store: store)
    let state = try! JSONDecoder().decode(DeviceServerState.self, from: Data(serverStateBody.utf8))
    #expect(sut.shouldApply(state))
    #expect(sut.pending == nil)
    #expect(store.load() == nil)
}

// MARK: applying the server's state

private func command(_ channel: String, layout: String = "single", quadrant: Int? = nil) -> CelestiCommand {
    CelestiCommand(type: "m3u", url: "https://example.test/\(channel).m3u8", quadrant: quadrant, layoutMode: layout, channelId: channel)
}

private func state(_ layout: String, _ commands: [CelestiCommand]) -> DeviceServerState {
    DeviceServerState(layoutMode: layout, activeChannelId: nil, activeQuadrants: [], stateUpdatedAt: nil, commands: commands)
}

@Test func theLibraryAlreadyPlayingTheServersChannelIsLeftAlone() {
    let plan = DeviceStateApplyPlan.make(
        server: state("single", [command("x")]),
        local: DeviceLocalPlayback(layout: .single, libraryChannelID: "x")
    )
    #expect(plan == DeviceStateApplyPlan(layout: .single, switchesLayout: false, stopsEverything: false, slotsToStop: [], commandsToPlay: []))

    let other = DeviceStateApplyPlan.make(
        server: state("single", [command("y")]),
        local: DeviceLocalPlayback(layout: .single, libraryChannelID: "x")
    )
    #expect(other.commandsToPlay == [command("y")])
}

@Test func singleWithNoCommandStops() {
    let plan = DeviceStateApplyPlan.make(server: state("single", []), local: DeviceLocalPlayback(layout: .quad, occupiedSlots: [0]))
    #expect(plan.stopsEverything)
    #expect(plan.commandsToPlay.isEmpty)
}

@Test func aLayoutChangeSwitchesThenPlaysEverySlot() {
    let commands = [command("a", layout: "quad", quadrant: 0), command("b", layout: "quad", quadrant: 2)]
    let plan = DeviceStateApplyPlan.make(server: state("quad", commands), local: DeviceLocalPlayback(layout: .single, libraryChannelID: "a"))
    #expect(plan == DeviceStateApplyPlan(layout: .quad, switchesLayout: true, stopsEverything: false, slotsToStop: [], commandsToPlay: commands))
}

@Test func slotsTheServerNoLongerListsAreStopped() {
    let commands = [command("a", layout: "emergency", quadrant: 1)]
    let plan = DeviceStateApplyPlan.make(
        server: state("emergency", commands + [CelestiCommand(type: "stop", quadrant: 4)]),
        local: DeviceLocalPlayback(layout: .emergency, occupiedSlots: [1, 4, 6])
    )
    #expect(plan.switchesLayout == false)
    #expect(plan.slotsToStop == [4, 6])
    // Only m3u/dash payloads are played.
    #expect(plan.commandsToPlay == commands)
}

@Test func anUnknownLayoutIsSingleAsLayoutModeFromReadsIt() {
    #expect(state("Quad", []).layout == .quad)
    #expect(state("theatre", []).layout == .single)
}

// MARK: report

@Test func theReportIsEncodedAsTheContractPins() throws {
    let report = DeviceStateReport.single(channelID: "c1", at: Date(timeIntervalSince1970: 1_798_156_800.123_456))
    let api = DeviceStateAPI(endpoint: endpoint, client: FakeStateServer([reply(200)]))
    let request = try api.request(for: report, deviceCode: "TV", credentials: MemoryCredentials())
    #expect(request.httpMethod == "PUT")
    #expect(request.url == endpoint)
    #expect(request.value(forHTTPHeaderField: "X-Device-ID") == "TV")
    #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
    #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
    #expect(String(data: request.httpBody!, encoding: .utf8)
        == #"{"activeChannelId":"c1","activeQuadrants":[],"changedAt":"2026-12-25T00:00:00.123Z","layoutMode":"single"}"#)

    let paired = try api.request(
        for: report,
        deviceCode: "TV",
        credentials: MemoryCredentials(DeviceCredential(token: "pmp_pat_fixture", expiresAt: "x"))
    )
    #expect(paired.value(forHTTPHeaderField: "Authorization") == "Bearer pmp_pat_fixture")
}

@Test func aStoppedTVSendsAnExplicitNullAndQuadSendsItsSlots() throws {
    let stopped = json(try DeviceStateReport.single(channelID: nil, at: Date(timeIntervalSince1970: 0)).body())
    #expect(stopped["activeChannelId"] is NSNull)

    let quad = DeviceStateReport(
        layoutMode: .quad,
        activeChannelId: "ignored",
        activeQuadrants: [.init(quadrant: 3, channelId: "b"), .init(quadrant: 0, channelId: "a")],
        changedAt: Date(timeIntervalSince1970: 0)
    )
    let body = json(try quad.body())
    #expect(body["layoutMode"] as? String == "quad")
    #expect(body["activeChannelId"] is NSNull)
    let slots = body["activeQuadrants"] as? [[String: Any]]
    #expect(slots?.map { $0["quadrant"] as? Int } == [0, 3])
    #expect(slots?.map { $0["channelId"] as? String } == ["a", "b"])
}

// MARK: responses

@Test @MainActor func a200AcknowledgesAndClearsThePendingReport() async {
    let store = MemoryReportStore()
    let server = FakeStateServer([reply(200, #"{"layoutMode":"single","activeChannelId":"c1","activeQuadrants":[],"stateUpdatedAt":"2026-12-25T00:00:20.000Z"}"#)])
    let sut = reporter(server, store: store)
    var applied: DeviceServerState?
    sut.onApplyServerState = { applied = $0 }
    sut.recordSingle(channelID: "c1")
    #expect(store.load() != nil)
    await sut.sendPending()
    #expect(sut.pending == nil)
    #expect(store.load() == nil)
    #expect(applied == nil)
}

@Test @MainActor func a409AppliesTheServersStateFromTheBody() async {
    let store = MemoryReportStore()
    let server = FakeStateServer([reply(409, serverStateBody)])
    let sut = reporter(server, store: store)
    var applied: DeviceServerState?
    sut.onApplyServerState = { applied = $0 }
    sut.recordSingle(channelID: "local")
    await sut.sendPending()
    #expect(applied?.activeChannelId == "server-channel")
    #expect(applied?.commands.first?.channelId == "server-channel")
    #expect(sut.pending == nil)
    #expect(store.load() == nil)
}

@Test(arguments: [404, 405]) @MainActor func anOldServerDropsTheReportQuietlyWithoutLooping(status: Int) async {
    let store = MemoryReportStore(.single(channelID: "c1", at: instant("2026-12-25T00:00:11.000Z")))
    let server = FakeStateServer([reply(status, "")])
    let sut = reporter(server, store: store)
    await sut.sendPending()
    #expect(sut.pending == nil)
    #expect(store.load() == nil)
    #expect(await server.requests.count == 1)
    // A later reconnect has nothing to send.
    sut.flush()
    await sut.sendPending()
    #expect(await server.requests.count == 1)
}

@Test @MainActor func failuresAreRetriedWithBackoffUntilAnswered() async {
    let store = MemoryReportStore(.single(channelID: "c1", at: instant("2026-12-25T00:00:11.000Z")))
    let server = FakeStateServer([nil, reply(503), reply(500), reply(200)])
    let delays = DelayRecorder()
    let sut = DeviceStateReporter(
        deviceCode: "TV",
        credentials: MemoryCredentials(),
        store: store,
        api: DeviceStateAPI(endpoint: endpoint, client: server),
        sleep: { await delays.record($0) }
    )
    await sut.sendPending()
    #expect(await server.requests.count == 4)
    #expect(await delays.values == [1, 2, 4])
    #expect(store.load() == nil)
    #expect(DeviceStateReportRetryPolicy.delay(afterAttempt: 20) == 60)
}

@Test @MainActor func aRevokedCredentialIsDroppedAndTheReportRetriedWithTheDeviceCode() async {
    let credentials = MemoryCredentials(DeviceCredential(token: "pmp_pat_fixture", expiresAt: "x"))
    let store = MemoryReportStore(.single(channelID: "c1", at: instant("2026-12-25T00:00:11.000Z")))
    let server = FakeStateServer([reply(401), reply(200)])
    let sut = reporter(server, store: store, credentials: credentials)
    await sut.sendPending()
    let requests = await server.requests
    #expect(requests.count == 2)
    #expect(requests[0].value(forHTTPHeaderField: "Authorization") == "Bearer pmp_pat_fixture")
    #expect(requests[1].value(forHTTPHeaderField: "Authorization") == nil)
    #expect(credentials.load() == nil)
    #expect(store.load() == nil)
}

private let libraryChannel = CelestiChannel(
    id: "c1", tvgName: "Uno", tvgLogo: "https://example.test/uno.png", streamUrl: "https://example.test/uno.m3u8",
    groupTitle: nil, medium: .television, nowPlayingUrl: URL(string: "https://example.test/uno.json")
)

@Test func aLibraryChoiceIsKeptAsTheM3UCommandMattoneWouldSend() {
    let command = CelestiCommand.singlePlayback(of: libraryChannel)
    #expect(command == CelestiCommand(
        type: "m3u", url: "https://example.test/uno.m3u8", title: "Uno", name: "Uno", logo: "https://example.test/uno.png",
        layoutMode: "single", channelId: "c1", medium: .television, nowPlayingUrl: "https://example.test/uno.json"
    ))
}

@Test @MainActor func aLocalChoiceIsPersistedWithTheCommandThatPlaysIt() {
    let store = MemoryReportStore()
    let sut = reporter(FakeStateServer([nil]), store: store, sleep: { _ in try? await Task.sleep(for: .seconds(3600)) })
    sut.recordSingle(channelID: "c1", playback: .singlePlayback(of: libraryChannel))
    #expect(store.load()?.report.activeChannelId == "c1")
    #expect(store.load()?.playback == [.singlePlayback(of: libraryChannel)])
    // Playback made in this launch is already on screen: nothing to restore.
    #expect(sut.takeRestorablePlayback().isEmpty)
    // Stopping keeps no command.
    sut.recordSingle(channelID: nil)
    #expect(store.load()?.playback == [])
}

@Test @MainActor func aColdStartRestoresTheTVsOwnChoiceOnceWithoutReportingIt() async {
    let report = DeviceStateReport.single(channelID: "c1", at: instant("2026-12-25T00:00:11.000Z"))
    let store = MemoryReportStore(report, playback: [.singlePlayback(of: libraryChannel)])
    let server = FakeStateServer([nil])
    let sut = reporter(server, store: store, sleep: { _ in try? await Task.sleep(for: .seconds(3600)) })
    #expect(sut.takeRestorablePlayback() == [.singlePlayback(of: libraryChannel)])
    // Handed out once: a later restart_app re-registration does not play it again.
    #expect(sut.takeRestorablePlayback().isEmpty)
    // Restoring records nothing new: the stored report is the same one, still pending.
    #expect(sut.pending == report)
    #expect(store.load()?.report == report)
    #expect(await server.requests.isEmpty)
}

@Test @MainActor func theStoredCommandsAreClearedOnA200() async {
    let store = MemoryReportStore(.single(channelID: "c1", at: instant("2026-12-25T00:00:11.000Z")), playback: [.singlePlayback(of: libraryChannel)])
    let sut = reporter(FakeStateServer([reply(200)]), store: store)
    await sut.sendPending()
    #expect(store.load() == nil)
    #expect(sut.takeRestorablePlayback().isEmpty)
}

@Test @MainActor func theStoredCommandsAreClearedOnA409AndTheServerStateApplied() async {
    let store = MemoryReportStore(.single(channelID: "c1", at: instant("2026-12-25T00:00:11.000Z")), playback: [.singlePlayback(of: libraryChannel)])
    let sut = reporter(FakeStateServer([reply(409, serverStateBody)]), store: store)
    var applied: DeviceServerState?
    sut.onApplyServerState = { applied = $0 }
    await sut.sendPending()
    #expect(applied?.activeChannelId == "server-channel")
    #expect(store.load() == nil)
    #expect(sut.takeRestorablePlayback().isEmpty)
}

@Test @MainActor func theStoredCommandsAreClearedWhenANewerServerStateWins() {
    let store = MemoryReportStore(.single(channelID: "c1", at: instant("2026-12-25T00:00:05.000Z")), playback: [.singlePlayback(of: libraryChannel)])
    let sut = reporter(FakeStateServer([reply(200)]), store: store)
    let state = try! JSONDecoder().decode(DeviceServerState.self, from: Data(serverStateBody.utf8))
    #expect(sut.shouldApply(state))
    #expect(store.load() == nil)
    #expect(sut.takeRestorablePlayback().isEmpty)
}

@Test @MainActor func anOlderServerStateKeepsTheStoredCommands() {
    let store = MemoryReportStore(.single(channelID: "c1", at: instant("2026-12-25T00:00:11.000Z")), playback: [.singlePlayback(of: libraryChannel)])
    let sut = reporter(FakeStateServer([nil]), store: store, sleep: { _ in try? await Task.sleep(for: .seconds(3600)) })
    let state = try! JSONDecoder().decode(DeviceServerState.self, from: Data(serverStateBody.utf8))
    #expect(sut.shouldApply(state) == false)
    #expect(store.load()?.playback == [.singlePlayback(of: libraryChannel)])
}

// MARK: persistence

@Test func thePendingReportSurvivesARestart() throws {
    let suite = "DeviceStateSyncTests-\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    let report = DeviceStateReport(
        layoutMode: .emergency,
        activeChannelId: nil,
        activeQuadrants: [.init(quadrant: 5, channelId: "e5")],
        changedAt: instant("2026-12-25T00:00:11.250Z")
    )
    let playback = [CelestiCommand(
        type: "m3u", url: "https://example.test/e5.m3u8", title: "E5", name: "E5", logo: "https://example.test/e5.png",
        quadrant: 5, layoutMode: "emergency", channelId: "e5", medium: .radio
    )]
    UserDefaultsDeviceStateReportStore(defaults: defaults).save(PendingDeviceState(report: report, playback: playback))
    // A new store over the same defaults is the next launch: the report and the commands that play it come back.
    let relaunched = UserDefaultsDeviceStateReportStore(defaults: defaults)
    #expect(relaunched.load() == PendingDeviceState(report: report, playback: playback))
    relaunched.clear()
    #expect(UserDefaultsDeviceStateReportStore(defaults: defaults).load() == nil)

    defaults.set(Data("garbage".utf8), forKey: "celesti.device-state-pending-report")
    #expect(UserDefaultsDeviceStateReportStore(defaults: defaults).load() == nil)
}

@Test @MainActor func theReporterPicksUpTheStoredReportAtLaunch() {
    let report = DeviceStateReport.single(channelID: "c1", at: instant("2026-12-25T00:00:11.000Z"))
    let sut = reporter(FakeStateServer([reply(200)]), store: MemoryReportStore(report))
    #expect(sut.pending == report)
}

@Test @MainActor func theSamePlaybackIsNotReportedTwiceWhilePending() async {
    let store = MemoryReportStore()
    // Unanswered attempts wait an hour (cancelled when superseded), so nothing spins.
    let sut = reporter(FakeStateServer([nil]), store: store, sleep: { _ in try? await Task.sleep(for: .seconds(3600)) })
    sut.recordSingle(channelID: "c1")
    let first = sut.pending
    sut.recordSingle(channelID: "c1")
    #expect(sut.pending == first)
    sut.recordSingle(channelID: "c2")
    #expect(sut.pending?.activeChannelId == "c2")
    #expect(store.load()?.report.activeChannelId == "c2")
}

private actor DelayRecorder {
    private(set) var values: [TimeInterval] = []
    func record(_ value: TimeInterval) { values.append(value) }
}
