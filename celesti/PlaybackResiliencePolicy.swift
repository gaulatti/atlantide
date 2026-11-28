import Foundation

enum PlaybackMediumPresentationPolicy {
    static func isAudioOnly(
        medium: CelestiChannelMedium,
        contentTypeIsAudio: Bool,
        hasVideo: Bool
    ) -> Bool {
        switch medium {
        case .radio: true
        case .television: false
        case .automatic: !hasVideo && contentTypeIsAudio
        }
    }

    static func ksPlayerAudioOnly(
        medium: CelestiChannelMedium,
        videoTrackCount: Int,
        audioTrackCount: Int,
        hasVideoSize: Bool,
        previous: Bool
    ) -> Bool {
        switch medium {
        case .radio: return true
        case .television: return false
        case .automatic:
            if videoTrackCount > 0 || hasVideoSize { return false }
            if audioTrackCount > 0 { return true }
            return previous
        }
    }
}

struct AutomaticAudioTrackConfirmation {
    private(set) var consecutiveAudioOnlySamples = 0
    private(set) var isAudioOnly = false
    private var assetHasVideo = false
    private var assetHasAudio = false

    mutating func recordAssetTracks(hasVideo: Bool, hasAudio: Bool) {
        assetHasVideo = assetHasVideo || hasVideo
        assetHasAudio = assetHasAudio || hasAudio
    }

    mutating func observe(hasVideo: Bool, hasAudio: Bool) -> Bool {
        if assetHasVideo || hasVideo {
            consecutiveAudioOnlySamples = 0
            isAudioOnly = false
        } else if assetHasAudio || hasAudio {
            consecutiveAudioOnlySamples = min(3, consecutiveAudioOnlySamples + 1)
            if consecutiveAudioOnlySamples == 3 { isAudioOnly = true }
        } else {
            consecutiveAudioOnlySamples = 0
        }
        return isAudioOnly
    }
}

enum PlaybackIdleTimerState {
    case inactive
    case playing
    case offlineProbe
}

enum PlaybackIdleTimerPolicy {
    static func isDisabled(for state: PlaybackIdleTimerState) -> Bool {
        state == .playing
    }

    static func isDisabledForLiveChannel(
        playbackState: ChannelViewingPlaybackState,
        applicationIsActive: Bool
    ) -> Bool {
        applicationIsActive && playbackState == .playing
    }
}

enum TelemetryLayoutMode: String, Encodable {
    case single
    case quad
    case emergency
}

struct PlaybackBufferProfile: Equatable {
    let preferredForwardDuration: TimeInterval
    let maximumDuration: TimeInterval
    let physicalMemoryMB: UInt64
    let lowMemory: Bool
}

enum PlaybackBufferPolicy {
    static func profile(
        for layoutMode: TelemetryLayoutMode,
        physicalMemoryMB: UInt64 = ProcessInfo.processInfo.physicalMemory / UInt64(1_024 * 1_024)
    ) -> PlaybackBufferProfile {
        let lowMemory = physicalMemoryMB <= 2_048
        let durations: (TimeInterval, TimeInterval)

        switch (layoutMode, lowMemory) {
        case (.emergency, true): durations = (6, 12)
        case (.emergency, false): durations = (8, 18)
        case (.quad, true): durations = (8, 18)
        case (.quad, false): durations = (12, 25)
        case (.single, true): durations = (15, 30)
        case (.single, false): durations = (20, 45)
        }

        return PlaybackBufferProfile(
            preferredForwardDuration: durations.0,
            maximumDuration: durations.1,
            physicalMemoryMB: physicalMemoryMB,
            lowMemory: lowMemory
        )
    }
}

enum PlaybackRecoveryPolicy {
    static let freezeTimeout: TimeInterval = 8
    static let recoveryWindow: TimeInterval = 90
    static let stableResetInterval: TimeInterval = 60
    static let routineHealthInterval: TimeInterval = 30

    static func isFrozen(
        claimsToBePlaying: Bool,
        lastPositionAdvancedAt: Date,
        now: Date
    ) -> Bool {
        claimsToBePlaying && now.timeIntervalSince(lastPositionAdvancedAt) >= freezeTimeout
    }

    static func recoveriesWithinWindow(_ recoveries: [Date], now: Date) -> [Date] {
        recoveries.filter { now.timeIntervalSince($0) <= recoveryWindow }
    }

    static func shouldEnterOfflineProbe(after recoveries: [Date], now: Date) -> Bool {
        recoveriesWithinWindow(recoveries, now: now).count >= 3
    }

    static func probeDelay(forAttempt attempt: Int) -> TimeInterval {
        guard attempt > 0 else { return 30 }
        let exponent = min(attempt - 1, 4)
        return min(300, 30 * pow(2, Double(exponent)))
    }

    static func shouldResetCircuit(
        claimsToBePlaying: Bool,
        stablePlaybackStartedAt: Date?,
        now: Date
    ) -> Bool {
        guard claimsToBePlaying, let stablePlaybackStartedAt else { return false }
        return now.timeIntervalSince(stablePlaybackStartedAt) >= stableResetInterval
    }

    static func shouldEmitRoutineHealth(lastEmittedAt: Date, now: Date) -> Bool {
        now.timeIntervalSince(lastEmittedAt) >= routineHealthInterval
    }
}

/// A play command that names what already plays, healthily, changes nothing. The backend re-sends a
/// device's stream commands whenever its command connection (re)opens, so treating each as a fresh
/// request tears the player down and rebuffers it on every reconnect.
enum PlaybackCommandPolicy {
    static func isDuplicate(
        requestedURL: String,
        requestedChannelID: String?,
        playingURL: String?,
        playingChannelID: String?,
        isHealthy: Bool
    ) -> Bool {
        isHealthy && playingURL == requestedURL && playingChannelID == requestedChannelID
    }
}

/// How long the app waits before reopening a command connection the server closed. A connection that
/// lasted is reopened after a second; one that keeps ending quickly backs off up to 30 seconds, so a
/// server that closes every few seconds is not answered with a tight loop of reconnects.
/// How the command stream waits before it reconnects (gaulatti/atlantide#38). Both a stream that ends normally and a
/// stream that fails wait 1 s, doubling to a 30 s cap, each wait jittered by ±20%. The backoff goes back to 1 s only
/// after a connection has held for 60 s, so a connection that drops straight after it opens keeps backing off.
enum CommandStreamReconnectPolicy {
    static let minimumHealthyLifetime: TimeInterval = 60
    static let initialBackoff: TimeInterval = 1
    static let maximumBackoff: TimeInterval = 30
    static let jitterFraction: Double = 0.2

    /// `connectionLifetime` is how long the connection that just ended was open (0 when it never opened).
    static func next(
        connectionLifetime: TimeInterval,
        previousBackoff: TimeInterval
    ) -> (delay: TimeInterval, nextBackoff: TimeInterval) {
        guard connectionLifetime < minimumHealthyLifetime else {
            return (initialBackoff, initialBackoff)
        }
        let delay = min(max(previousBackoff, initialBackoff), maximumBackoff)
        return (delay, min(delay * 2, maximumBackoff))
    }

    /// The wait actually slept: `delay` scaled by a factor from ±20%. `factor` is injected so tests are exact.
    static func jittered(
        _ delay: TimeInterval,
        factor: (ClosedRange<Double>) -> Double = { Double.random(in: $0) }
    ) -> TimeInterval {
        delay * factor((1 - jitterFraction)...(1 + jitterFraction))
    }
}

struct PlaybackRequestArbiter {
    struct Request: Equatable, Sendable {
        fileprivate let generation: UInt64
    }

    private var generation: UInt64 = 0

    mutating func begin() -> Request {
        generation &+= 1
        return Request(generation: generation)
    }

    mutating func invalidate() {
        generation &+= 1
    }

    func currentRequest() -> Request {
        Request(generation: generation)
    }

    func accepts(_ request: Request) -> Bool {
        request.generation == generation
    }
}

enum EmergencyCarouselPolicy {
    static func healthySlots(assignedSlots: [Int], offlineSlots: Set<Int>) -> [Int] {
        assignedSlots.filter { !offlineSlots.contains($0) }
    }

    static func visibleSlots(
        assignedSlots: [Int],
        offlineSlots: Set<Int>,
        windowStartSlot: Int?
    ) -> [Int?] {
        let healthy = healthySlots(assignedSlots: assignedSlots, offlineSlots: offlineSlots)
        guard !healthy.isEmpty else { return [nil, nil] }
        let startIndex = healthy.firstIndex(of: windowStartSlot ?? healthy[0]) ?? 0
        return [
            healthy[startIndex],
            healthy.count > 1 ? healthy[(startIndex + 1) % healthy.count] : nil,
        ]
    }
}

/// A telemetry metadata value as the endpoint types it: a number, a flag or text.
enum TelemetryMetadataValue: Encodable, Equatable {
    case number(Double)
    case flag(Bool)
    case text(String)

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .number(let value): try container.encode(value)
        case .flag(let value): try container.encode(value)
        case .text(let value): try container.encode(value)
        }
    }
}

enum TelemetryPrivacy {
    private static let maximumIdentityLength = 128
    private static let maximumMetadataEntries = 16

    static func boundedIdentity(_ value: String?) -> String? {
        guard let value else { return nil }
        return String(value.prefix(maximumIdentityLength))
    }

    /// The metadata the telemetry endpoint accepts (mattone's `METADATA_RULES`): a fixed set of keys, each
    /// with a typed value, at most 16 entries. Anything else makes the whole event a 400, so the app
    /// sends only these, converted from the string values the call sites collect.
    static func backendMetadata(_ metadata: [String: String]?) -> [String: TelemetryMetadataValue]? {
        guard let metadata else { return nil }
        var accepted: [String: TelemetryMetadataValue] = [:]
        for (rawKey, rawValue) in metadata.sorted(by: { $0.key < $1.key }) {
            guard let (key, value) = backendEntry(key: rawKey, value: rawValue) else { continue }
            accepted[key] = value
            if accepted.count == maximumMetadataEntries { break }
        }
        return accepted.isEmpty ? nil : accepted
    }

    private static func backendEntry(key: String, value: String) -> (String, TelemetryMetadataValue)? {
        func number(_ range: ClosedRange<Double>) -> TelemetryMetadataValue? {
            guard let parsed = Double(value), parsed.isFinite, range.contains(parsed) else { return nil }
            return .number(parsed)
        }
        func text(_ limit: Int) -> TelemetryMetadataValue? {
            value.count <= limit ? .text(value) : nil
        }
        func choice(_ values: [String]) -> TelemetryMetadataValue? {
            values.contains(value) ? .text(value) : nil
        }
        func flag() -> TelemetryMetadataValue? {
            switch value {
            case "true": .flag(true)
            case "false": .flag(false)
            default: nil
            }
        }
        let accepted: TelemetryMetadataValue?
        let backendKey: String
        switch key {
        case "healthy", "isPlaying", "recoveryExhausted", "success":
            backendKey = key; accepted = flag()
        case "state":
            // The player's own state names, as the backend's boolean `isPlaying`.
            backendKey = "isPlaying"
            accepted = value == "ready" || value == "playing" ? .flag(true) : (value == "buffering" ? .flag(false) : nil)
        case "bufferedDurationMs":
            backendKey = key; accepted = number(0...3_600_000)
        case "liveOffsetMs":
            backendKey = key; accepted = number(-1...3_600_000)
        case "playbackSpeed":
            backendKey = key; accepted = number(0...4)
        case "bytesLoaded", "bytesTransferred":
            backendKey = "bytesLoaded"; accepted = number(0...9_007_199_254_740_991)
        case "throughputBps", "observedBitrate":
            backendKey = "throughputBps"; accepted = number(0...9_007_199_254_740_991)
        case "status":
            backendKey = key; accepted = number(0...599)
        case "hardwareDecoders", "softwareDecoders", "hardwareVideoDecoders", "softwareVideoDecoders":
            backendKey = key; accepted = number(0...32)
        case "result":
            backendKey = key; accepted = choice(["success", "failure", "canceled", "unknown"])
        case "dataType":
            backendKey = key; accepted = choice(["manifest", "media", "drm", "unknown"])
        case "recoveryResult":
            backendKey = key; accepted = choice(["started", "success", "failure", "exhausted"])
        case "eventName":
            backendKey = key; accepted = text(128)
        case "page", "message":
            backendKey = key; accepted = text(256)
        case "method":
            backendKey = key; accepted = text(16)
        default:
            return nil
        }
        return accepted.map { (backendKey, $0) }
    }
}
