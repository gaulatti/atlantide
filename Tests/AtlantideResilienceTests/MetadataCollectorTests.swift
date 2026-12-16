import AVFoundation
import Foundation
import Testing
@testable import AtlantideResilience

/// Models AVFoundation's weak delegate without attaching an item or starting playback.
private final class MockMetadataOutput: AVPlayerItemMetadataOutput, @unchecked Sendable {
    weak var installedDelegate: (any AVPlayerItemMetadataOutputPushDelegate)?
    var installedQueue: DispatchQueue?

    override func setDelegate(_ delegate: (any AVPlayerItemMetadataOutputPushDelegate)?, queue: DispatchQueue?) {
        installedDelegate = delegate
        installedQueue = queue
    }
}

@MainActor
private func presentation() -> PlaybackPresentation {
    PlaybackPresentation(
        source: .remoteCommand,
        radioName: "Test Radio",
        streamTitle: nil,
        isAudioOnly: true,
        isBuffering: false
    )
}

@MainActor
@Test func aTitleReachesTheCurrentPresentationWhileTheControllerKeepsTheCollector() throws {
    let controller = PlayerController()
    let output = MockMetadataOutput(identifiers: nil)
    controller.currentPresentation = presentation()
    var deliverTitle: (@MainActor @Sendable (String?) -> Void)?
    autoreleasepool {
        // Capture the callback supplied by PlayerController, rather than duplicating it in a test holder.
        controller.installMetadataCollector(on: output) { callback in
            deliverTitle = callback
            return MetadataCollector(onTitle: callback)
        }
    }
    try #require(output.installedDelegate != nil)
    #expect(output.installedDelegate === controller.metadataCollector)
    #expect(output.installedQueue === DispatchQueue.main)
    var published: PlaybackPresentation?
    controller.onPresentationChanged = { published = $0 }

    try #require(deliverTitle)("Morning Mix")

    #expect(controller.currentPresentation?.streamTitle == "Morning Mix")
    #expect(published?.streamTitle == "Morning Mix")
    #expect(published?.radioName == "Test Radio")
}

@MainActor
@Test func aLaterTitleReplacesTheEarlierOne() throws {
    let controller = PlayerController()
    let output = MockMetadataOutput(identifiers: nil)
    controller.currentPresentation = presentation()
    var deliverTitle: (@MainActor @Sendable (String?) -> Void)?
    controller.installMetadataCollector(on: output) { callback in
        deliverTitle = callback
        return MetadataCollector(onTitle: callback)
    }
    let callback = try #require(deliverTitle)
    callback("Morning Mix")
    // A title must update the current presentation, not a snapshot captured at installation.
    controller.currentPresentation?.radioName = "Changed Radio"
    callback("Evening News")
    #expect(controller.currentPresentation?.streamTitle == "Evening News")
    #expect(controller.currentPresentation?.radioName == "Changed Radio")
    callback(nil)
    #expect(controller.currentPresentation?.streamTitle == nil)
    controller.currentPresentation = nil
    callback("No presentation")
    #expect(controller.currentPresentation == nil)
}

@MainActor
@Test func metadataWithoutATitleIsIgnored() async {
    let output = MockMetadataOutput(identifiers: nil)
    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
        var deliveries = 0
        let collector = MetadataCollector { title in
            deliveries += 1
            #expect(deliveries == 1)
            #expect(title == "Only Title")
            continuation.resume()
        }
        let artist = AVMutableMetadataItem()
        artist.identifier = .commonIdentifierArtist
        artist.value = "Someone" as NSString
        collector.metadataOutput(output, didOutputTimedMetadataGroups: [
            AVTimedMetadataGroup(items: [artist], timeRange: .zero)
        ], from: nil)
        let title = AVMutableMetadataItem()
        title.identifier = .commonIdentifierTitle
        title.value = "Only Title" as NSString
        collector.metadataOutput(output, didOutputTimedMetadataGroups: [
            AVTimedMetadataGroup(items: [title], timeRange: .zero)
        ], from: nil)
    }
}

@MainActor
@Test func stoppingTheControllerFreesItsCollectorAndTheOutputLosesItsDelegate() {
    let controller = PlayerController()
    let output = MockMetadataOutput(identifiers: nil)
    // Exercise the default production factory as well as the injected callback path.
    autoreleasepool { controller.installMetadataCollector(on: output) }
    weak var collector = controller.metadataCollector
    #expect(collector != nil)

    autoreleasepool { controller.stop() }

    #expect(controller.metadataCollector == nil)
    #expect(collector == nil)
    #expect(output.installedDelegate == nil)
}

@MainActor
@Test func replacingTheCollectorReleasesThePreviousOne() {
    let controller = PlayerController()
    let firstOutput = MockMetadataOutput(identifiers: nil)
    let nextOutput = MockMetadataOutput(identifiers: nil)
    autoreleasepool { controller.installMetadataCollector(on: firstOutput) }
    weak var previousCollector = controller.metadataCollector

    autoreleasepool { controller.installMetadataCollector(on: nextOutput) }

    #expect(previousCollector == nil)
    #expect(firstOutput.installedDelegate == nil)
    #expect(nextOutput.installedDelegate === controller.metadataCollector)
}

@MainActor
@Test func anUnheldCollectorIsFreedBeforeAnyTitleArrives() {
    let output = MockMetadataOutput(identifiers: nil)
    weak var collector: MetadataCollector?
    autoreleasepool {
        let temporary = MetadataCollector { _ in }
        collector = temporary
        output.setDelegate(temporary, queue: DispatchQueue.main)
    }
    #expect(collector == nil)
    #expect(output.installedDelegate == nil)
}

@MainActor
@Test func collectorCallbackDoesNotRetainTheController() throws {
    var controller: PlayerController? = PlayerController()
    weak var weakController = controller
    let output = MockMetadataOutput(identifiers: nil)
    var deliverTitle: (@MainActor @Sendable (String?) -> Void)?
    controller?.installMetadataCollector(on: output) { callback in
        deliverTitle = callback
        return MetadataCollector(onTitle: callback)
    }
    controller = nil
    #expect(weakController == nil)
    try #require(deliverTitle)("After release")
}
