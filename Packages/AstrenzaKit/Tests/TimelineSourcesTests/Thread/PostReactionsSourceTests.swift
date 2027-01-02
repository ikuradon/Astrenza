import HomeTimeline
import NostrKit
import NostrTestSupport
import ResolverCore
import Testing
import TimelineRows

@testable import TimelineSources

/// The reactions under an opened post: what others did from the store, what the account did from its own marks.
@MainActor
struct PostReactionsSourceTests {
  private static let me = TestSigner(label: "chips-me")
  private static let people = (0..<30).map { TestSigner(label: "chips-\($0)") }
  private static let post = people[0].sign(createdAt: 100, kind: 1, content: "the post")

  private static func reaction(
    _ person: TestSigner, _ second: Int64, _ content: String, _ tags: [NostrKit.Tag] = []
  ) -> Event {
    person.sign(createdAt: second, kind: 7, tags: [["e", post.id.hex]] + tags, content: content)
  }

  /// A detail of the post, and the account whose it is.
  @MainActor
  private struct Bed {
    let store: PostThreadSourceTests.SharedStore
    let feed: PostThreadFeed
    let own = OwnActivityModel(account: me.publicKey)
    let source: PostThreadSource

    init(_ events: [Event]) async throws {
      store = PostThreadSourceTests.SharedStore([post] + events)
      feed = PostThreadFeed(store: store)
      source = PostThreadSource(own: own)
      try await read()
      source.take(try await feed.read(post.postName))
    }

    func read(_ events: [Event] = [], mutes: MuteRules = .none) async throws {
      store.add(events)
      source.take(try await feed.readReactions(to: post.postName, mutes: mutes))
    }

    var shown: PostThreadReactions { source.reactions.shown(on: post.id) }
    var said: [String] { shown.chips.map { "\($0.emoji.content)\($0.count)\($0.isOwn ? "*" : "")" } }
  }

  /// The account's reaction shows at the tap and is not counted again once the store has it.
  @Test func theAccountsReactionCountsOnceFromTheTapOn() async throws {
    let party = try #require(ReactionEmoji("🎉"))
    let bed = try await Bed([Self.reaction(Self.people[1], 200, "🎉"), Self.reaction(Self.people[2], 201, "+")])
    #expect(bed.said == ["+1", "🎉1"])
    bed.own.expect(.reaction(party), true, on: Self.post.id)
    #expect(bed.said == ["+1", "🎉2*"])
    let mine = Self.reaction(Self.me, 300, "🎉")
    bed.own.apply([mine])
    bed.own.settle(.reaction(party), on: Self.post.id)
    #expect(bed.source.reactions.touches([mine]))
    try await bed.read([mine])
    #expect(bed.said == ["+1", "🎉2*"])
    #expect(
      bed.source.reactions.people(of: .reaction(party), on: Self.post.id)
        == [Self.me.publicKey, Self.people[1].publicKey])
    bed.own.expect(.reaction(party), false, on: Self.post.id)
    #expect(bed.said == ["+1", "🎉1"])
  }

  /// A chip under the finger must not become another: only a pull to refresh sorts them again.
  @Test func anEmojiKeepsItsPlaceUntilAPull() async throws {
    let bed = try await Bed([Self.reaction(Self.people[1], 200, "+")])
    try await bed.read((2...4).map { Self.reaction(Self.people[$0], 300, "🎉") })
    #expect(bed.said == ["+1", "🎉3"])
    bed.source.reactions.sortAgain()
    try await bed.read()
    #expect(bed.said == ["🎉3", "+1"])
  }

  /// What a relay says it has counts only where it has more than was read, and numbers that may be too low say so.
  @Test func aRelayWithMoreSaysHowMany() async throws {
    let bed = try await Bed([Self.reaction(Self.people[1], 200, "+"), Self.reaction(Self.people[2], 201, "+")])
    let reactions = bed.source.reactions
    reactions.asked(isCut: false)
    reactions.counted = PostCounts(reactions: 90, reposts: 7)
    #expect(!bed.shown.isCut && bed.shown.counted == nil && bed.shown.reposts == 0)
    reactions.asked(isCut: true)
    #expect(bed.shown.isCut && bed.shown.counted == 90 && bed.shown.reposts == 7)
    reactions.counted = PostCounts(reactions: 2)
    #expect(bed.shown.counted == nil)
    reactions.asked(isCut: false, isUnanswered: true)
    #expect(bed.shown.isCut)
  }

  @Test func aMutedPersonsReactionLeaves() async throws {
    let bed = try await Bed([Self.reaction(Self.people[1], 200, "🎉"), Self.reaction(Self.people[2], 201, "+")])
    let muted = MuteItem(kind: .person, value: Self.people[1].publicKey.hex)
    try await bed.read(mutes: MuteRules([muted], account: Self.me.publicKey, at: 0, version: 1))
    #expect(bed.said == ["+1"])
  }

  /// Anybody can send any number of emoji: a few show and are loaded, the account's own always.
  @Test func moreEmojiThanFitAreCounted() async throws {
    let events = Self.people.enumerated().map { number, person in
      Self.reaction(person, 200 + Int64(number), ":e\(number):", [["emoji", "e\(number)", Self.picture(number)]])
    }
    let bed = try await Bed(events)
    #expect(bed.shown.chips.count == PostThreadReactions.maximumChips && bed.shown.others == 6)
    bed.own.apply([Self.reaction(Self.me, 400, ":mine:", [["emoji", "mine", Self.picture(29)]])])
    #expect(bed.shown.chips.last?.emoji.id == Self.picture(29) && bed.shown.chips.last?.count == 2)
    let jobs = bed.source.otherJobs.filter { if case .image = $0 { true } else { false } }
    #expect(jobs.count == PostThreadReactions.maximumChips + 1 && jobs.contains(.image(Self.picture(29), .emoji)))
    bed.source.receive(resolved: [.image(Self.picture(29), .emoji)])
    #expect(bed.shown.picturesReady == 1 && !bed.source.otherJobs.contains(.image(Self.picture(29), .emoji)))
  }

  private static func picture(_ number: Int) -> String { "https://example.com/\(number).png" }

  /// A menu names the first who reacted, so their profiles are looked for before anybody asks who it was.
  @Test func thePeopleAMenuNamesAreLookedUp() async throws {
    let events = Self.people.enumerated().map { Self.reaction($1, 200 + Int64($0), "+") }
    let known = try #require(Self.people.last)
    let bed = try await Bed(events + [known.sign(createdAt: 50, kind: 0, content: #"{"name":"Known"}"#)])
    let rows = PostThreadRows(bed.source, host: .manual())
    let shown = rows.people(of: .reaction(.heart))
    #expect(shown.count == 30 && shown.first.count == PostReactions.namedOfEach)
    #expect(shown.first.first?.person == known.publicKey && shown.first.first?.profile?.name == "Known")
    let late = Self.people[28]
    #expect(bed.source.otherJobs.count == 7 && bed.source.otherJobs.contains(.profile(late.publicKey)))
    bed.source.takeProfiles(in: [late.sign(createdAt: 50, kind: 0, content: #"{"name":"Late"}"#)])
    #expect(rows.people(of: .reaction(.heart)).first[1].profile?.name == "Late" && bed.source.otherJobs.count == 6)
  }

  /// The row under the post comes with it, and is measured whenever its chips change.
  @Test func theRowOfTheReactionsDeclaresItsChanges() async throws {
    let bed = try await Bed([])
    let rows = PostThreadRows(bed.source, host: .manual())
    var batches: [TimelineApplyBatch] = []
    rows.addApplyObserver { batches.append($0) }
    rows.tick(now: 1)
    #expect(rows.rowIDs.dropFirst().first == PostThreadRows.reactionsID)
    try await bed.read([Self.reaction(Self.people[1], 200, "+")])
    rows.tick(now: 2)
    #expect(batches.last?.updatedIDs == [PostThreadRows.reactionsID])
    #expect(batches.last?.heightChanges.keys.contains(PostThreadRows.reactionsID) == true)
  }

  /// A pull that brings one more reaction brought something, though no post came.
  @Test func aReactionAPullBringsIsNew() async throws {
    let bed = try await Bed([Self.reaction(Self.people[1], 200, "+")])
    var host = HomeSourceHost.manual()
    host.pulls = HandClock().host
    let rows = PostThreadRows(bed.source, host: host)
    for (late, said) in [([Self.reaction(Self.people[2], 201, "+")], nil), ([], PullResult.nothingNew)] {
      rows.refreshAction = { round in
        try? await bed.read(late)
        round.hear(.answered)
        return true
      }
      rows.refresh()
      while rows.isRefreshing { await Task.yield() }
      #expect(rows.pulls?.said == said)
    }
  }

  /// With the reactions at the top edge the first reply is what is read.
  @Test func reactionsThatComeAtTheTopEdgeLeaveTheReplyBeingRead() async throws {
    let reply = Self.people[1].sign(
      createdAt: 150, kind: 1, tags: [["e", Self.post.id.hex, "", "root"]], content: "a reply")
    let bed = try await Bed([reply])
    let rows = PostThreadRows(bed.source, host: .manual())
    let (hold, placement) = (FakeHold(), PostThreadRowsTests.Placement())
    (rows.growthHold, rows.rowPlacement) = (hold, placement)
    rows.tick(now: 1)
    rows.didRestore()
    rows.restoredReferenceEnded(.touch)
    (hold.distance, placement.offset) = (-3, 70)
    rows.readingAnchor = TimelineAnchor(rowID: PostThreadRows.reactionsID, offset: -10)
    try await bed.read([Self.reaction(Self.people[1], 200, "+")])
    rows.tick(now: 2)
    #expect(rows.pendingRestore == TimelineAnchor(rowID: HomeTimelineSource.rowID(reply.id), offset: 70))
  }
}
