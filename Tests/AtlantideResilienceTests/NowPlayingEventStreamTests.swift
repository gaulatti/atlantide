import Foundation
import Testing
@testable import AtlantideResilience

private func parse(_ text: String) -> [ServerSentEvent] {
    var parser = ServerSentEventParser()
    return text.utf8.flatMap { parser.append($0) }
}

@Suite struct NowPlayingEventStreamTests {
    @Test func blankLineDispatchesTheNowPlayingEventAndSurvivesTheSplit() {
        let events = parse("event: now-playing\ndata: {\"album\":\"A\"}\n\n")

        #expect(events == [ServerSentEvent(name: "now-playing", data: "{\"album\":\"A\"}")])
    }

    @Test func blankLinesAreTheOnlyDispatchSignal() {
        // No blank line yet, so nothing is dispatched.
        #expect(parse("event: now-playing\ndata: {}\n").isEmpty)
    }

    @Test func crlfCommentsAndMultilineDataAreHandled() {
        let events = parse("event: now-playing\r\n: keep-alive\r\ndata: {\r\ndata: \"album\":\"B\"}\r\n\r\n")

        #expect(events == [ServerSentEvent(name: "now-playing", data: "{\n\"album\":\"B\"}")])
    }

    @Test func consecutiveEventsAreSplitAtEachBlankLine() {
        let events = parse("event: now-playing\ndata: one\n\nevent: other\ndata: two\n\n")

        #expect(events == [
            ServerSentEvent(name: "now-playing", data: "one"),
            ServerSentEvent(name: "other", data: "two"),
        ])
    }

    @Test func eventWithoutAnEventFieldUsesTheDefaultName() {
        #expect(parse("data: plain\n\n") == [ServerSentEvent(name: "message", data: "plain")])
    }

    @Test func blankLineWithoutDataDispatchesNothingAndResetsTheEventName() {
        // The first blank line has no data, so it dispatches nothing and clears the event name.
        let events = parse("event: now-playing\n\ndata: next\n\n")

        #expect(events == [ServerSentEvent(name: "message", data: "next")])
    }

    @Test func byteAtATimeFeedMatchesWholeBodyFeed() {
        let body = "event: now-playing\ndata: {\"title\":\"C\"}\n\n"
        var parser = ServerSentEventParser()
        var events: [ServerSentEvent] = []
        for byte in body.utf8 {
            events += parser.append(byte)
        }

        #expect(events == parse(body))
        #expect(events.count == 1)
    }
}
