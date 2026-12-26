import FakeRelay
import NostrKit
import NostrTestSupport
import RelayCore
import RelayPool
import RelayPoolTestSupport
import Store
import StoreCore
import SyncCore
import Synchronization
import Testing

@testable import Sync

/// A search the user goes on with as a timeline (docs/spec.md, "Timelines"): relay C searches.
@Suite(.serialized, .hangCap)
struct SyncShellSearchTimelineTests {
  typealias Fix = SyncFixtures
  typealias World = SideWorld

  static let words = #"cats -dogs "a b" lang:en"#

  static func post(_ second: Int64, _ words: String = Self.words) -> Event {
    World.stranger.sign(createdAt: second, kind: 1, content: "\(words) \(second)")
  }

  static func filter(_ words: String = Self.words, by authors: [TestSigner]? = nil) throws -> PostFilter {
    try #require(
      PostFilter(
        relays: [Fix.relayC], posts: Filter(authors: authors?.map(\.publicKey), kinds: [1], search: words)))
  }

  /// Relay C searches as `configure` says, newest first unless it says otherwise, and tells so of itself.
  static func world(
    _ finds: [Event] = [], notes: [RelayURL: [Event]] = [:], says document: RelayInformationDocument? = searches,
    configure: @escaping (inout FakeRelayConfig) -> Void = { _ in }
  ) async throws -> SyncTestBed {
    let bed = try World.make(
      notes: notes.merging([Fix.relayC: finds]) { $0 + $1 },
      configure: [
        Fix.relayC: {
          $0.search.isByTime = true
          configure(&$0)
        }
      ])
    bed.fetcher.set(document, for: Fix.relayC)
    await bed.discoverAndStart()
    return bed
  }

  static let searches = RelayInformationDocument(supportedNIPs: [1, 11, 50])

  /// What a call of the timeline returns once the relays answered it.
  static func result<Result: Sendable>(
    in bed: SyncTestBed, of call: @escaping @Sendable () async -> Result
  ) async -> Result {
    let ended = Mutex(false)
    let task = Task {
      let result = await call()
      ended.withLock { $0 = true }
      return result
    }
    _ = await spin(until: {
      await bed.settle()
      return ended.withLock { $0 }
    })
    return await task.value
  }

  /// What the timeline reads from the store, newest first.
  static func shown(_ filter: PostFilter, in bed: SyncTestBed) throws -> [Int64] {
    let sent = SentFilter(
      filter.posts, by: Set(filter.relays), for: TimelineSearch(filter.posts, of: Fix.account.publicKey))
    return try bed.store.timelinePage(matching: sent, from: nil, direction: .older, inclusive: false, limit: 1000)
      .map(\.createdAt)
  }

  static func covered(_ filter: PostFilter, in bed: SyncTestBed) throws -> [ClosedRange<Int64>] {
    try bed.store.completedIntervals(relay: Fix.relayC, shape: filter.posts.shape, account: Fix.account.publicKey)
  }

  /// It holds what its relay found and what is new, a post Home brought from elsewhere among them, and no other post
  /// with these words. Nobody else is asked: not the account's relays, nor those of the person the filter names.
  @Test func itsWordsGoToItsRelayAlone() async throws {
    let bob = Fix.authors[1]
    let mine = { (second: Int64) in bob.sign(createdAt: second, kind: 1, content: "\(Self.words) \(second)") }
    let elsewhere = mine(Fix.now - 50)
    let bed = try await Self.world(
      [mine(Fix.now - 100), mine(Fix.now - 200), bob.sign(createdAt: Fix.now - 30, kind: 1, content: "other")],
      notes: [Fix.relayB: [elsewhere]])
    let filter = try Self.filter(by: [bob])
    await bed.sync.writer.storeForTest([try #require(VerifiedEvent(verifying: mine(Fix.now - 200)))], from: Fix.relayA)
    _ = await bed.open(.filter(filter))
    #expect(try Self.shown(filter, in: bed) == [Fix.now - 100, Fix.now - 200])
    let state = await bed.side
    #expect(state.gaps.isEmpty && state.leftOut.isEmpty && state.sendsNoNews.isEmpty)
    #expect(try !Self.covered(filter, in: bed).isEmpty)

    await bed.publish(mine(Fix.now + 1), on: Fix.relayC)
    #expect(try Self.shown(filter, in: bed) == [Fix.now + 1, Fix.now - 100, Fix.now - 200])
    let asked = bed.asked(Fix.relayC).joined().filter { $0.kinds == [1] }
    #expect(!asked.isEmpty && asked.allSatisfy { $0.search == Self.words && $0.authors == [bob.publicKey] })
    for relay in [Fix.bootA, Fix.bootB, Fix.own, Fix.relayA, Fix.relayB] {
      #expect(bed.asked(relay).joined().allSatisfy { $0.search == nil }, "\(relay)")
    }
    #expect(try bed.store.storedCoverage(account: Fix.account.publicKey, relays: [Fix.relayB]).intervals.isEmpty)
  }

  /// Below the last post it goes on, over years in which nobody wrote these words, and what was missed while the app
  /// was away is a gap that is filled from the side the user taps.
  @Test func itPagesBackAndFillsWhatItMissed() async throws {
    let day: Int64 = 86_400
    let old = [2, 3, 40, 400].map { Self.post(Fix.now - $0 * day) }
    let bed = try await Self.world([Self.post(Fix.now - 100)] + old) { $0.silentCap = 4 }
    let filter = try Self.filter()
    let timeline = await bed.open(.filter(filter))
    #expect(try Self.shown(filter, in: bed) == [Fix.now - 100])
    var (through, span) = (Fix.now - day, day)
    while try Self.shown(filter, in: bed).count < 5 {
      let from = through
      let result = await Self.result(in: bed) { [span] in
        await timeline.loadOlder(through: from, span: span, tapped: true, below: nil)
      }
      guard case .answered = result.outcome else {
        Issue.record("\(result)")
        break
      }
      (through, span) = (result.slice.lowerBound - 1, min(span * 4, EndSliceRequest.longestOfSearch))
    }
    #expect(try Self.shown(filter, in: bed) == [Fix.now - 100] + old.map(\.createdAt))

    let missed = (1...30).map { Self.post(bed.unixNow + $0) }
    bed.network.setReachable(Fix.relayC, false)
    await bed.drop(Fix.relayC)
    await bed.advance(by: .seconds(60))
    bed.network.store(missed, on: Fix.relayC)
    bed.network.setReachable(Fix.relayC, true)
    await bed.advance(by: .seconds(60))
    let gaps = await bed.side.gaps
    #expect(gaps.count == 1)
    let gap = try #require(gaps.last)
    let before = try Self.shown(filter, in: bed)
    _ = await Self.result(in: bed) { await timeline.fillGap(gap, end: .older(span: 3600)) }
    let filled = Set(try Self.shown(filter, in: bed)).subtracting(before)
    #expect(filled.contains(gap.lowerBound) || filled.contains(gap.lowerBound + 1), "\(gap), \(filled.sorted())")
  }

  /// What one timeline found shows in it alone, though another holds some of the same posts; and what is read of the one
  /// says nothing of the other, nor of the same relay without the words.
  @Test func twoTimelinesFindTheSamePost() async throws {
    let both = Self.post(Fix.now - 100, "cats and dogs")
    let bed = try await Self.world([both, Self.post(Fix.now - 200, "cats"), Self.post(Fix.now - 300, "dogs")])
    let (cats, dogs) = (try Self.filter("cats"), try Self.filter("dogs"))
    await bed.open(.filter(cats)).close()
    #expect(try Self.shown(dogs, in: bed).isEmpty && Self.covered(dogs, in: bed).isEmpty)
    _ = await bed.open(.filter(dogs))
    #expect(try Self.shown(cats, in: bed) == [Fix.now - 100, Fix.now - 200])
    #expect(try Self.shown(dogs, in: bed) == [Fix.now - 100, Fix.now - 300])
    let all = Filter(kinds: [1]).shape
    #expect(
      try bed.store.completedIntervals(relay: Fix.relayC, shape: all, account: Fix.account.publicKey).isEmpty)
  }

  // MARK: - Relays that do it another way

  /// Nothing older can be asked for below an answer that is not newest first. What it brought shows, nothing is claimed,
  /// and the relay is not asked again before the user pulls.
  @Test func aRelayThatSortsByFitIsSetAsideWithTheReason() async throws {
    let bed = try await Self.world([200, 50, 300, 100].map { Self.post(Fix.now - $0) }) { $0.search.isByTime = false }
    let filter = try Self.filter()
    let timeline = await bed.open(.filter(filter))
    #expect(await bed.side.leftOut == [Fix.relayC: .sortsByFit])
    #expect(try Self.shown(filter, in: bed) == [50, 100, 200, 300].map { Fix.now - $0 })
    #expect(try Self.covered(filter, in: bed).isEmpty)
    #expect(await bed.side.gaps.isEmpty)
    let asked = bed.asked(Fix.relayC).count
    await bed.advance(by: .minutes(10))
    #expect(bed.asked(Fix.relayC).count == asked)
    bed.network.store([Self.post(Fix.now - 20)], on: Fix.relayC)
    _ = await Self.result(in: bed) { await timeline.refresh() }
    #expect(try Self.shown(filter, in: bed).first == Fix.now - 20)
    #expect(await bed.side.leftOut == [Fix.relayC: .sortsByFit])
  }

  /// A relay that ends each search with its answer still makes a timeline, without a marker for the time since. It is
  /// asked again now and then, each time later, and with the next pull.
  @Test func aRelayThatEndsTheSearchBringsWhatIsNewLater() async throws {
    let bed = try await Self.world([Self.post(Fix.now - 100)]) {
      $0.search.endReason = "error: live updates unavailable: too many concurrent REQs"
    }
    let filter = try Self.filter()
    let timeline = await bed.open(.filter(filter))
    let state = await bed.side
    #expect(state.sendsNoNews == [Fix.relayC] && state.leftOut.isEmpty && state.gaps.isEmpty)
    #expect(try Self.shown(filter, in: bed) == [Fix.now - 100])
    let asked = bed.asked(Fix.relayC).count
    await bed.advance(by: .seconds(30))
    #expect(bed.asked(Fix.relayC).count == asked, "not at once")
    bed.network.store([Self.post(Fix.now + 30)], on: Fix.relayC)
    await bed.advance(by: .seconds(20))
    let resting = await bed.side
    #expect(resting.leftOut.isEmpty && resting.gaps.isEmpty && resting.sendsNoNews == [Fix.relayC], "it is not away")
    await bed.advance(by: .minutes(2))
    #expect(try Self.shown(filter, in: bed).first == Fix.now + 30)
    await bed.advance(by: .minutes(60))
    #expect(bed.asked(Fix.relayC).count - asked < 24, "\(bed.asked(Fix.relayC).count - asked) requests in an hour")
    #expect(await bed.side.gaps.isEmpty)
    let new = bed.unixNow
    bed.network.store([Self.post(new)], on: Fix.relayC)
    _ = await Self.result(in: bed) { await timeline.refresh() }
    #expect(try Self.shown(filter, in: bed).first == new)
  }

  /// A refusal is told in the relay's words, and one that does not say it searches never sees the words.
  @Test func aRelayThatDoesNotSearchIsNamedWithTheReason() async throws {
    let refusing = try await Self.world([Self.post(Fix.now - 100)]) { $0.search.refusal = "blocked: at most 3 words" }
    _ = await refusing.open(.filter(try Self.filter()))
    #expect(await refusing.side.leftOut == [Fix.relayC: .searchRefused("blocked: at most 3 words")])
    #expect(try Self.covered(try Self.filter(), in: refusing).isEmpty)

    let silent = try await Self.world(says: RelayInformationDocument(supportedNIPs: [1, 11]))
    _ = await silent.open(.filter(try Self.filter()))
    #expect(await silent.side.leftOut == [Fix.relayC: .doesNotSearch])
    #expect(silent.asked(Fix.relayC).joined().allSatisfy { $0.search == nil })

    let unknown = try await Self.world([Self.post(Fix.now - 100)], says: nil)
    _ = await unknown.open(.filter(try Self.filter()))
    #expect(try Self.shown(try Self.filter(), in: unknown) == [Fix.now - 100], "one that says nothing is tried")
  }
}
