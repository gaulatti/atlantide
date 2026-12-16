import Foundation
import Testing
@testable import AtlantideResilience

/// Feeds the bytes of `text` through the splitter and returns every dispatched now-playing payload.
private func dispatchedPayloads(from text: String) -> [String] {
    var splitter = NowPlayingEventSplitter()
    var payloads: [String] = []
    for byte in text.utf8 {
        if let payload = splitter.append(byte) {
            payloads.append(payload)
        }
    }
    return payloads
}

@Test func blankLineDispatchesTheNowPlayingEventWithItsData() {
    let payloads = dispatchedPayloads(from: "event: now-playing\ndata: {\"album\":\"Live\"}\n\n")

    #expect(payloads == [#"{"album":"Live"}"#])
}

@Test func blankLinesSurviveTheSplitAndDelimitEachEvent() {
    let payloads = dispatchedPayloads(
        from: "event: now-playing\ndata: {\"album\":\"One\"}\n\nevent: now-playing\ndata: {\"album\":\"Two\"}\n\n"
    )

    #expect(payloads == [#"{"album":"One"}"#, #"{"album":"Two"}"#])
}

@Test func extraBlankLineAfterDispatchDoesNotRedispatch() {
    let payloads = dispatchedPayloads(from: "event: now-playing\ndata: {\"album\":\"One\"}\n\n\n\n")

    #expect(payloads == [#"{"album":"One"}"#])
}

@Test func blankLineWithoutTheEventNameDispatchesNothing() {
    let payloads = dispatchedPayloads(from: "data: {\"album\":\"Orphan\"}\n\n")

    #expect(payloads.isEmpty)
}

@Test func blankLineBeforeTheDataDispatchesNothingAndTheEventNameIsForgotten() {
    let payloads = dispatchedPayloads(from: "event: now-playing\n\ndata: {\"album\":\"Late\"}\n\n")

    #expect(payloads.isEmpty)
}

@Test func trailingCarriageReturnsAreDroppedFromLines() {
    let payloads = dispatchedPayloads(from: "event: now-playing\r\ndata: {\"album\":\"Crlf\"}\r\n\r\n")

    #expect(payloads == [#"{"album":"Crlf"}"#])
}

@Test func otherEventNamesAndCommentLinesAreIgnored() {
    let payloads = dispatchedPayloads(
        from: ": keep-alive\n\nevent: heartbeat\ndata: {\"tick\":1}\n\nevent: now-playing\ndata: {\"album\":\"Kept\"}\n\n"
    )

    #expect(payloads == [#"{"album":"Kept"}"#])
}

@Test func multipleDataLinesJoinWithNewlines() {
    let payloads = dispatchedPayloads(from: "event: now-playing\ndata: {\ndata: \"album\":\"Multi\"}\n\n")

    #expect(payloads == ["{\n\"album\":\"Multi\"}"])
}

@Test func dataWithoutAnySpaceAfterTheColonIsAccepted() {
    let payloads = dispatchedPayloads(from: "event:now-playing\ndata:{\"album\":\"Tight\"}\n\n")

    #expect(payloads == [#"{"album":"Tight"}"#])
}

@Test func anEventWithoutItsClosingBlankLineIsNeverDispatched() {
    let payloads = dispatchedPayloads(from: "event: now-playing\ndata: {\"album\":\"Open\"}\n")

    #expect(payloads.isEmpty)
}

@Test func unknownFieldsAndLinesWithoutAColonDoNotDisturbTheEvent() {
    let payloads = dispatchedPayloads(from: "id: 7\nretry\nevent: now-playing\ndata: {}\n\n")

    #expect(payloads == ["{}"])
}
