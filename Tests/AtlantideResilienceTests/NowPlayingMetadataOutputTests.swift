import AVFoundation
import XCTest
@testable import AtlantideResilience

/// A recovery retry replaces the player item. The replacement must carry a metadata output for the
/// same collector, or the song stops updating after the retry.
@MainActor
final class NowPlayingMetadataOutputTests: XCTestCase {
    func testTheOutputIsAddedToTheItemAndReportsToTheCollectorOnTheMainQueue() {
        // A composition has no URL, so nothing is read from disk or the network.
        let item = AVPlayerItem(asset: AVMutableComposition())
        let collector = RecordingMetadataCollector()

        let output = item.addNowPlayingMetadataOutput(reportingTo: collector)

        XCTAssertTrue(item.outputs.contains { $0 === output })
        XCTAssertTrue(output.delegate === collector)
        XCTAssertTrue(output.delegateQueue === DispatchQueue.main)
    }

    func testAReplacementItemReportsToTheSameCollector() {
        let collector = RecordingMetadataCollector()
        let first = AVPlayerItem(asset: AVMutableComposition())
        let replacement = AVPlayerItem(asset: AVMutableComposition())

        let firstOutput = first.addNowPlayingMetadataOutput(reportingTo: collector)
        let replacementOutput = replacement.addNowPlayingMetadataOutput(reportingTo: collector)

        XCTAssertFalse(firstOutput === replacementOutput)
        XCTAssertEqual(replacement.outputs.count, 1)
        XCTAssertTrue(replacementOutput.delegate === collector)
    }
}

private final class RecordingMetadataCollector: NSObject, AVPlayerItemMetadataOutputPushDelegate {}
