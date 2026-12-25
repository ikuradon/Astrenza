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
    SpamRules(known: people.union([alice]), hashtags: ["nostr"])
  }

  static let strong = SpamRules(known: [alice], hashtags: ["nostr"], foldsManyPosts: true)

  static func list(
    _ events: [Event], mutes: MuteRules = .none, saved: HomeSavedPosition? = nil, spam: SpamRules = rules()
  ) async throws -> List {
    try await List(events, condition: nil, hashtag: "nostr", mutes: mutes, spam: spam, saved: saved)
  }

  private static func muted(_ kind: MuteItem.Kind, _ value: String) -> MuteRules {
    MuteRules([MuteItem(kind: kind, value: value)], account: alice, at: 0, version: 1)
  }

  private func row(_ event: Event) -> TimelineRowID { HomeTimelineSource.rowID(event.id) }

  private func shown(_ list: List) -> [HomeMute] { list.source.rowIDs.compactMap { list.source.post($0)?.mute } }

  /// Pulls, the account following `people` by now.
  private func pull(_ list: List, mutes: MuteRules? = nil, following people: Set<PublicKey> = []) async {
    await pull(list, mutes: mutes, by: Self.rules(following: people))
  }

  private func pull(_ list: List, mutes: MuteRules? = nil, by spam: SpamRules) async {
    list.source.mutes.judge = { [feed = list.feed] in try? await feed.judge($0, spam: spam) }
    if let mutes { list.source.mutes.atPull = { mutes } }
    list.source.refreshAction = { _ in }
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

  /// The whole one of two that say the same leaves for a mute: the other is a repetition of nothing.
  @Test func aCopyIsWholeOnceTheFirstOneLeft() async throws {
    let list = try await Self.list([Self.post(Self.newest), Self.post(Self.newest - 10, by: Self.other)])
    #expect(shown(list) == [.none, .folded(.repeatedText)])
    await pull(list, mutes: Self.muted(.person, Self.stranger.hex))
    #expect(list.posts == [Self.newest - 10] && shown(list) == [.none])
  }

  /// The app opens again on the post that was being read, though a newer one says the same: that one folds.
  @Test func thePostBeingReadIsTheOneThatStaysWhole() async throws {
    let read = Self.post(Self.newest - 100)
    let list = try await Self.list(
      [Self.post(Self.newest, by: Self.other), read], saved: HomeSavedPosition(post: read.id, offset: -40))
    #expect(shown(list) == [.folded(.repeatedText), .none])
    #expect(list.source.pendingRestore == TimelineAnchor(rowID: row(read), offset: -40))
  }

  // MARK: Many posts by one person

  /// As many as stay whole, newest first.
  private static let few = (0..<SpamRules.mostPosts).map { post(newest - Int64($0), "Lamp no. \($0)") }
  private static let whole = few.map { _ in HomeMute.none }

  @Test func aNewerPostOfTheSamePersonFoldsItself() async throws {
    let list = try await Self.list(Self.few, spam: Self.strong)
    var resized: Set<TimelineRowID> = []
    list.source.addApplyObserver { resized.formUnion($0.heightChanges.keys) }
    try await list.deliver([Self.post(Self.newest + 10, "One more lamp")])
    #expect(shown(list) == [.folded(.manyPosts)] + Self.whole)
    await pull(list, by: Self.strong)
    #expect(shown(list) == [.folded(.manyPosts)] + Self.whole)
    #expect(resized.isEmpty)
  }

  /// The setting changed while the list shows: a mute judges what it holds by the new rules, and still nothing moves
  /// before a pull.
  @Test func anotherStrengthCountsFromTheNextPull() async throws {
    let list = try await Self.list(Self.few + [Self.post(Self.newest - 60, "An older lamp")])
    #expect(shown(list) == Self.whole + [.none])
    list.source.mutes.judge = { [feed = list.feed] in try? await feed.judge($0, spam: Self.strong) }
    list.source.setMutes(Self.muted(.word, "nobody says this"))
    await list.source.mutes.judging?.value
    list.tick()
    #expect(shown(list) == Self.whole + [.none])
    await pull(list, by: Self.strong)
    #expect(shown(list) == Self.whole + [.folded(.manyPosts)])
    await pull(list, by: .off)
    #expect(shown(list) == Self.whole + [.none])
  }

  /// One of the whole ones leaves for a mute, so there is room for the next one.
  @Test func aFoldedPostIsWholeOnceThereIsRoom() async throws {
    let list = try await Self.list(Self.few + [Self.post(Self.newest - 60, "An older one")], spam: Self.strong)
    #expect(shown(list) == Self.whole + [.folded(.manyPosts)])
    await pull(list, mutes: Self.muted(.word, "no. 1"), by: Self.strong)
    #expect(shown(list) == Self.whole)
    #expect(list.posts.last == Self.newest - 60)
  }
}
