import Foundation
import Testing
@testable import AtlantideResilience

private func channel(_ id: String) -> CelestiChannel {
    CelestiChannel(id: id, tvgName: id.uppercased(), tvgLogo: nil, streamUrl: "https://example.test/\(id).m3u8",
                   groupTitle: nil, medium: .television)
}

private func summary(_ id: String, count: Int = 3) -> CelestiChannelGroupSummary {
    CelestiChannelGroupSummary(id: id, name: id, channelCount: count, kind: .collection)
}

@Test func aServerChannelAlreadyInTheGroupKeepsTheGroupAsIs() {
    let group = CelestiChannelGroup(id: "news", name: "News", channels: [channel("a"), channel("b")], total: 5)
    #expect(group.presenting(channel("b")) == group)
}

@Test func aServerChannelOutsideTheGroupIsListedFirstAndCounted() {
    let group = CelestiChannelGroup(id: "news", name: "News", channels: [channel("a"), channel("b")], total: 5)
    let shown = group.presenting(channel("sky"))
    #expect(shown.channels.map(\.id) == ["sky", "a", "b"])
    #expect(shown.total == 6)
    #expect(shown.id == "news")
}

@Test func theNextPageDoesNotDuplicateAPrependedChannel() {
    let shown = CelestiChannelGroup(id: "news", name: "News", channels: [channel("a")], total: 2)
        .presenting(channel("sky"))
    let next = CelestiChannelGroup(id: "news", name: "News", channels: [channel("sky"), channel("c")], total: 2)
    #expect(shown.appendingPage(next).channels.map(\.id) == ["sky", "a", "c"])
}

@Test func theRememberedGroupWinsWhenTheTVStillHasIt() {
    let groups = [summary("smart"), summary("news"), summary("kids")]
    #expect(LastChannelGroupStore.choose(remembered: summary("kids"), from: groups)?.id == "kids")
}

@Test func aGoneOrEmptyRememberedGroupFallsBackToTheFirstWithChannels() {
    let groups = [summary("empty", count: 0), summary("news"), summary("kids", count: 0)]
    #expect(LastChannelGroupStore.choose(remembered: summary("gone"), from: groups)?.id == "news")
    #expect(LastChannelGroupStore.choose(remembered: summary("kids"), from: groups)?.id == "news")
    #expect(LastChannelGroupStore.choose(remembered: nil, from: groups)?.id == "news")
    #expect(LastChannelGroupStore.choose(remembered: nil, from: []) == nil)
}

@Test func theLastGroupSurvivesARelaunch() throws {
    let defaults = try #require(UserDefaults(suiteName: "ChannelGuidePresentationTests-\(UUID().uuidString)"))
    LastChannelGroupStore(defaults: defaults).save(summary("kids"))
    #expect(LastChannelGroupStore(defaults: defaults).load() == summary("kids"))
}

@Test func onlySingleLayoutM3UCommandsWithAChannelOpenInTheGuidePlayer() throws {
    let single = CelestiCommand(type: "m3u", url: "https://example.test/sky.m3u8", title: "Sky", name: "SKY News",
                                logo: "https://example.test/sky.png", layoutMode: "single",
                                channelId: "sky", medium: .television)
    let played = try #require(single.singlePlaybackChannel)
    #expect(played.id == "sky")
    #expect(played.tvgName == "SKY News")
    #expect(played.streamUrl == "https://example.test/sky.m3u8")
    #expect(played.medium == .television)
    #expect(CelestiCommand.singlePlayback(of: channel("a")).singlePlaybackChannel?.id == "a")

    #expect(CelestiCommand(type: "m3u", url: "https://example.test/x", layoutMode: nil, channelId: "x")
        .singlePlaybackChannel?.id == "x")
    #expect(CelestiCommand(type: "m3u", url: "https://example.test/x", quadrant: 1, layoutMode: "quad",
                           channelId: "x").singlePlaybackChannel == nil)
    #expect(CelestiCommand(type: "m3u", url: "https://example.test/x", quadrant: 2, layoutMode: "emergency",
                           channelId: "x").singlePlaybackChannel == nil)
    #expect(CelestiCommand(type: "m3u", url: "https://example.test/x", layoutMode: "single")
        .singlePlaybackChannel == nil)
    #expect(CelestiCommand(type: "m3u", url: "not a url", layoutMode: "single", channelId: "x")
        .singlePlaybackChannel == nil)
    #expect(CelestiCommand(type: "dash", url: "https://example.test/x.mpd", layoutMode: "single", channelId: "x")
        .singlePlaybackChannel == nil)
}
