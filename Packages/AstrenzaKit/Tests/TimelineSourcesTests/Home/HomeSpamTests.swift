import HomeTimeline
import NostrKit
import Testing
import TimelineRows

@testable import TimelineSources

private typealias Fix = HomeFixtures

/// Posts that look like spam in a hashtag's timeline (docs/spec.md, "Search and hashtags"): one line, which nothing that
/// comes later makes of a post that shows.
@MainActor @Suite(.hangCap)
struct HomeSpamTests {
  typealias List = HomeNarrowTests.List
  static let (alice, stranger, other) = (HomeNarrowTests.alice, HomeNarrowTests.stranger, Fix.key(8))
  static let newest = HomeNarrowTests.newest
  static let offer = String(repeating: "Lamps for everybody, today! ", count: 5) + "#nostr"

  static func post(_ second: Int64, _ text: String = offer, by author: PublicKey = stranger) -> Event {
    Fix.event(author, second, tags: [["t", "nostr"]], content: text)
  }

  static func rules(following people: Set<PublicKey> = []) -> SpamRules {
    SpamRules(known: people.union([alice]), hashtag: "nostr")
  }

  static func list(
    _ events: [Event], mutes: MuteRules = .none, saved: HomeSavedPosition? = nil
  ) async throws -> List {
    try await List(events, condition: nil, hashtag: "nostr", mutes: mutes, spam: rules(), saved: saved)
  }

  private static func muted(_ kind: MuteItem.Kind, _ value: String) -> MuteRules {
    MuteRules([MuteItem(kind: kind, value: value)], account: alice, at: 0, version: 1)
  }

  private func row(_ event: Event) -> TimelineRowID { HomeTimelineSource.rowID(event.id) }

  private func shown(_ list: List) -> [HomeMute] { list.source.rowIDs.compactMap { list.source.post($0)?.mute } }

  /// Pulls, the account following `people` by now.
  private func pull(_ list: List, mutes: MuteRules? = nil, following people: Set<PublicKey> = []) async {
    list.source.mutes.judge = { [feed = list.feed] in try? await feed.judge($0, spam: Self.rules(following: people)) }
    if let mutes { list.source.mutes.atPull = { mutes } }
    list.source.refreshAction = {}
    list.source.refresh()
    while list.source.isRefreshing { await Task.yield() }
    list.tick()
  }

  /// It counts as unread like any other post, and what a tap opened stays open.
  @Test func aLateCopyFoldsItselfAndNotTheOneThatShows() async throws {
    let first = Self.post(Self.newest)
    let list = try await Self.list([first])
    var resized: Set<TimelineRowID> = []
    list.source.addApplyObserver { resized.formUnion($0.heightChanges.keys) }
    let copy = Self.post(Self.newest + 10, by: Self.other)
    try await list.deliver([copy])
    #expect(shown(list) == [.folded(.repeatedText), .none])
    #expect(resized.isEmpty)
    #expect(list.source.unreadCount == 1)

    list.source.perform(.revealPost(copy.id))
    list.tick()
    #expect(shown(list) == [.revealed, .none])
    #expect(resized == [row(copy)])
    await pull(list)
    #expect(shown(list) == [.revealed, .none])
  }

  @Test func somebodyFollowedMeanwhileUnfoldsAtThePull() async throws {
    let many = Self.post(Self.newest, (0..<30).map { "#tag\($0)" }.joined(separator: " "))
    let list = try await Self.list([many])
    #expect(shown(list) == [.folded(.manyHashtags)])
    await pull(list, following: [Self.stranger])
    #expect(shown(list) == [.none])
  }

  /// A muted post is left out as ever, so it is no post of the list that another one repeats. A new mute of a folded one
  /// leaves its height, and the pull takes it away.
  @Test func aMutedPostStaysMuted() async throws {
    let posts = [Self.post(Self.newest), Self.post(Self.newest - 10, by: Self.other)]
    let mutes = Self.muted(.person, Self.stranger.hex)
    let without = try await Self.list(posts, mutes: mutes)
    #expect(without.posts == [Self.newest - 10] && shown(without) == [.none])
    let ofMuted = try await Self.list(posts, mutes: Self.muted(.hashtag, "nostr"))
    #expect(shown(ofMuted) == [.collapsed, .collapsed])

    let list = try await Self.list([posts[1], Self.post(Self.newest + 10)])
    #expect(shown(list) == [.none, .folded(.repeatedText)])
    list.source.mutes.judge = { [feed = list.feed] in try? await feed.judge($0) }
    list.source.setMutes(Self.muted(.person, Self.other.hex))
    await list.source.mutes.judging?.value
    list.tick()
    #expect(shown(list) == [.none, .collapsed])
    await pull(list, mutes: Self.muted(.person, Self.other.hex))
    #expect(list.posts == [Self.newest + 10])
  }

  /// Every pull settles the posts of a list on the main actor, Home's too, which folds none. It goes over them once, as
  /// new verdicts do: a sort that takes the posts out to compare them cost seven times as much.
  @Test func aPullOfALongListTakesNoLongerThanItsVerdicts() {
    var list = HomeMaterializer(authors: nil, rowCap: .max)
    _ = list.start((0..<3_000).map { Self.post(Self.newest - $0, "note \($0)") }, cut: false)
    let clock = ContinuousClock()
    // The best of some, taken in turn: other tests run beside this one.
    var (settling, judging) = (Duration.seconds(60), Duration.seconds(60))
    for _ in 0..<7 {
      settling = min(settling, clock.measure { _ = list.settleMutes() })
      judging = min(judging, clock.measure { _ = list.judged([], among: []) { _ in nil } })
    }
    #expect(settling < judging * 2, "\(settling) and \(judging)")
  }

  /// The app opens again on the post that was being read, though a newer one says the same: that one folds.
  @Test func thePostBeingReadIsTheOneThatStaysWhole() async throws {
    let read = Self.post(Self.newest - 100)
    let list = try await Self.list(
      [Self.post(Self.newest, by: Self.other), read], saved: HomeSavedPosition(post: read.id, offset: -40))
    #expect(shown(list) == [.folded(.repeatedText), .none])
    #expect(list.source.pendingRestore == TimelineAnchor(rowID: row(read), offset: -40))
  }
}
