import Foundation
import HomeTimeline
import NostrKit
import NostrTestSupport
import RelayCore
import Store
import StoreCore
import Sync
import SyncCore
import Testing
import TimelineSources

@testable import Astrenza

/// A search kept as a timeline (docs/spec.md, "Timelines").
@MainActor
struct SearchTimelineTests {
  static let signer = TestSigner(label: "search-timeline")
  static let relays = ["a", "b", "c"].map { RelayURL("wss://\($0).example.com") }

  private static func subject(_ words: String, on relays: [RelayURL] = [relays[0]]) throws -> TimelineSubject {
    .filter(try #require(PostFilter(relays: relays, posts: Filter(kinds: [1], search: words))))
  }

  private static func search(_ words: String) throws -> TimelineSearch {
    try #require(TimelineSearch(Filter(kinds: [1], search: words), of: signer.publicKey))
  }

  /// What was found for a search is forgotten with the last timeline that asks for it, once that one is deleted or
  /// searches for something else.
  @Test func whatWasFoundGoesWithTheLastTimeline() async throws {
    let store = try GRDBStore()
    let timelines = TimelinesModel(account: Self.signer.publicKey, store: store, events: store)
    let post = Self.signer.sign(createdAt: 100, kind: 1, content: "cats and dogs")
    for words in ["cats", "dogs"] {
      timelines.add(.own(try Self.subject(words)))
      let search = try Self.search(words)
      try store.noteSearch(search, on: [Self.relays[0]])
      _ = try store.insert(
        [try #require(VerifiedEvent(verifying: post))], from: Self.relays[0], noting: [post.id], for: search)
    }
    timelines.add(.own(try Self.subject("dogs"), HomeCondition(.media)))
    #expect(timelines.listed.map(timelines.title(of:)).first == "cats · a.example.com")
    let found = { (words: String) in
      let search = try Self.search(words)
      return try !store.sent([post.id], as: SentFilter(search.shape.filter, by: [Self.relays[0]], for: search)).isEmpty
    }
    #expect(try found("cats") && found("dogs"))

    timelines.change(timelines.listed[0].id, to: .own(try Self.subject("birds")))
    await eventually { (try? found("cats")) == false }
    timelines.delete(at: [1])
    timelines.add(.own(try Self.subject("fish")))
    timelines.delete(at: [2])
    #expect(try found("dogs"), "another timeline searches for it")
    timelines.delete(at: [1])
    await eventually { (try? found("dogs")) == false }
    #expect(try store.event(id: post.id) != nil)
  }

  /// Each relay that does something else is named with it, until the reader puts that away; the diagnostics keep it.
  @Test func aRelayThatDoesNotFitIsNamedWithTheReason() throws {
    var state = SyncState()
    let subject = try Self.subject("cats", on: Self.relays)
    #expect(SearchTimelineNotice(state, of: subject) == nil)
    state.leftOut = [Self.relays[0]: .sortsByFit, Self.relays[1]: .searchRefused("blocked:\nat most 3 words")]
    state.sendsNoNews = [Self.relays[2]]
    let notice = try #require(SearchTimelineNotice(state, of: subject))
    #expect(
      notice.lines == [
        "a.example.com lists what fits best, not what is newest. It cannot be asked for older posts.",
        "b.example.com refused the search: “blocked: at most 3 words”",
        "c.example.com sends no new posts by itself. Pull down to ask for them.",
      ])
    #expect(SearchTimelineNotice(state, of: .hashtag("cats")) == nil)
    #expect(DiagnosticsSummary(state).leftOut.count == 3)

    let timelines = TimelinesModel(account: Self.signer.publicKey, store: MemoryUserTimelines())
    timelines.add(.own(subject))
    timelines.show(timelines.listed[0].id)
    #expect(timelines.notice(notice) == notice)
    timelines.putAway(notice)
    #expect(timelines.notice(notice) == nil)
    // As while the others are asked again or cannot be reached.
    state.leftOut = [Self.relays[0]: .sortsByFit, Self.relays[1]: .notConnected]
    state.sendsNoNews = []
    #expect(SearchTimelineNotice(state, of: subject) != nil)
    #expect(timelines.notice(SearchTimelineNotice(state, of: subject)) == nil, "it says nothing else")
    state.leftOut[Self.relays[1]] = .doesNotSearch
    #expect(timelines.notice(SearchTimelineNotice(state, of: subject)) != nil, "it says something else now")
  }

  /// Without any relay left the end of the list says why; while a relay was not heard yet, it waits.
  @Test func theEndOfTheListSaysWhyNoRelayIsAsked() throws {
    let subject = try Self.subject("cats", on: Array(Self.relays[0...1]))
    var state = SyncState()
    FixtureData.home(&state, now: .now)
    state.leftOut = [Self.relays[0]: .doesNotSearch, Self.relays[1]: .notConnected]
    #expect(!HomeTimelineModel.endConditions(state, of: subject).started)
    state.leftOut[Self.relays[1]] = .noSigner
    let conditions = HomeTimelineModel.endConditions(state, of: subject)
    #expect(conditions.started)
    #expect(
      conditions.noRelayReason == """
        a.example.com does not say that it can search, so it is not asked.
        b.example.com: AUTH needs a key or a signer
        """)
  }
}
