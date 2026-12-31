import AstrenzaCore
import FakeRelay
import Foundation
import NostrKit
import NostrTestSupport
import RelayCore
import RelayPool
import RelayPoolTestSupport
import Store
import StoreCore
import SyncCore
import Testing

@testable import Sync

/// Somebody's Home, and a hashtag, in place of Home (docs/spec.md, "Timelines"): the account follows author 0, who
/// writes to relay A; the person follows author 0 and author 1, who writes to relay B.
enum SideWorld {
  typealias Fix = SyncFixtures

  static let person = TestSigner(label: "side-person")
  static let stranger = TestSigner(label: "side-stranger")

  static func contactList(_ follows: [TestSigner], at time: Int64 = Fix.now - 4000) -> Event {
    person.sign(createdAt: time, kind: 3, tags: follows.map { ["p", $0.publicKey.hex] }, content: "")
  }

  static func tagged(_ second: Int64, _ hashtag: String = "nostr") -> Event {
    stranger.sign(createdAt: second, kind: 1, tags: [["t", hashtag]], content: "tagged \(second)")
  }

  static func make(
    notes: [RelayURL: [Event]] = [:], reads: [RelayURL] = [Fix.own], hasPersonsList: Bool = true,
    configure: [RelayURL: (inout FakeRelayConfig) -> Void] = [:], settings: SyncSettings = Fix.settings,
    store: GRDBStore? = nil
  ) throws -> SyncTestBed {
    let authors = Fix.authors
    let lists =
      [
        Fix.account.sign(createdAt: Fix.now - 5000, kind: 3, tags: [["p", authors[0].publicKey.hex]], content: ""),
        Fix.account.sign(createdAt: Fix.now - 5000, kind: 10_002, tags: reads.map { ["r", $0.string] }, content: ""),
        Fix.relayList(authors[0], write: [Fix.relayA]), Fix.relayList(authors[1], write: [Fix.relayB]),
        Fix.relayList(authors[2], write: [Fix.relayC]),
      ] + (hasPersonsList ? [contactList([authors[0], authors[1]])] : [])
    let relays = [Fix.bootA, Fix.bootB, Fix.own, Fix.relayA, Fix.relayB, Fix.relayC].map { url in
      Fix.relay(url, (url == Fix.bootA ? lists : []) + (notes[url] ?? []), configure: configure[url] ?? { _ in })
    }
    return try SyncTestBed(account: Fix.account.publicKey, settings: settings, relays: relays, store: store)
  }
}

extension SyncTestBed {
  func open(_ subject: TimelineSubject) async -> TimelineSync {
    let timeline = await sync.openTimeline(subject)
    await settle()
    return timeline
  }

  var side: SyncState { get async { await sync.side?.state ?? SyncState() } }

  /// Sockets opened to the relay in all.
  func sockets(to relay: RelayURL) -> Int {
    transport.actions.count { if case .open(_, let url) = $0 { RelayURL(url) == relay } else { false } }
  }

  /// The filters sent to the relay, and what the relay still streams.
  func asked(_ relay: RelayURL) -> [[Filter]] {
    let sockets = Set(
      transport.actions.compactMap { action -> Int? in
        if case .open(let socket, let url) = action, RelayURL(url) == relay { socket } else { nil }
      })
    return transport.actions.compactMap { action in
      guard case .send(let socket, let text) = action, sockets.contains(socket),
        case .req(_, let filters)? = try? ClientMessage(json: Array(text.utf8))
      else { return nil }
      return filters
    }
  }

  func streams(_ relay: RelayURL) -> [[Filter]] { Array((network.relay(relay)?.subscriptions ?? [:]).values) }

  func stored(_ filter: Filter) throws -> Set<EventID> { Set(try store.events(matching: filter).map(\.id)) }
}

@Suite(.serialized, .hangCap)
struct SyncShellSideTests {
  typealias Fix = SyncFixtures
  typealias World = SideWorld

  @Test func somebodysHomeIsReadFromTheirFollowsRelaysAndEndsWhenLeft() async throws {
    let (alice, bob) = (Fix.authors[0], Fix.authors[1])
    let notes = [Fix.relayA: Fix.notes(alice, count: 2), Fix.relayB: Fix.notes(bob, count: 2)]
    let bed = try World.make(notes: notes)
    await bed.discoverAndStart()
    #expect(try bed.stored(Filter(authors: [bob.publicKey], kinds: [1])).isEmpty)
    let home = await bed.state

    let timeline = await bed.open(.home(of: World.person.publicKey))
    let people = Set(await timeline.authors() ?? [])
    #expect(people == [alice.publicKey, bob.publicKey, World.person.publicKey])
    #expect(try bed.stored(Filter(authors: [bob.publicKey], kinds: [1])) == Set(notes[Fix.relayB]?.map(\.id) ?? []))
    let state = await bed.side
    #expect(state.discovery.phase == .finished && state.plan?.follows == 2 && state.gaps.isEmpty && !state.resuming)
    #expect(bed.sockets(to: Fix.relayA) == 1, "Home's connection serves both")
    let live = bob.sign(createdAt: Fix.now, kind: 1, content: "live")
    await bed.publish(live, on: Fix.relayB)
    #expect(try bed.store.event(id: live.id) != nil)

    // Home reads and says what it did before: the same people, no gap for one it does not follow.
    #expect(Set(await bed.sync.homeAuthors() ?? []) == [alice.publicKey, Fix.account.publicKey])
    let after = await bed.state
    #expect(after.plan == home.plan && after.gaps == home.gaps)

    await timeline.close()
    await bed.settle()
    #expect(bed.streams(Fix.relayB).isEmpty)
    await bed.advancePastIdle()
    let sessions = await bed.sync.sessions
    #expect(sessions[Fix.relayB] == nil && sessions[Fix.relayA] != nil)
    #expect(bed.streams(Fix.relayA).allSatisfy { $0.allSatisfy { $0.authors?.contains(bob.publicKey) != true } })
    let late = bob.sign(createdAt: Fix.now + 1, kind: 1, content: "late")
    await bed.publish(late, on: Fix.relayB)
    let followed = alice.sign(createdAt: Fix.now + 1, kind: 1, content: "home")
    await bed.publish(followed, on: Fix.relayA)
    #expect(try bed.store.event(id: late.id) == nil && bed.store.event(id: followed.id) != nil)
    #expect(await timeline.fillGap(1...2, end: .newer).asked == nil, "a call after the end returns")
  }

  /// Opened again soon, it starts from the list kept, asks nobody for it, and pages only what came meanwhile.
  @Test func aTimelineOpenedAgainGoesOnFromWhatIsStored() async throws {
    let bob = Fix.authors[1]
    let bed = try World.make(notes: [Fix.relayB: Fix.notes(bob, count: 2)])
    await bed.discoverAndStart()
    await bed.open(.home(of: World.person.publicKey)).close()
    await bed.settle()
    let missed = bob.sign(createdAt: Fix.now + 5, kind: 1, content: "missed")
    bed.network.store([missed], on: Fix.relayB)
    let lists = { bed.asked(Fix.bootA).joined().count { $0.kinds?.contains(3) == true } }
    let asked = lists()
    await bed.advance(by: .seconds(60))
    _ = await bed.open(.home(of: World.person.publicKey))
    #expect(try bed.store.event(id: missed.id) != nil)
    #expect(asked > 0 && lists() == asked, "no list is asked for again")
    #expect(await bed.side.gaps.isEmpty)
    let pages = bed.asked(Fix.relayB).suffix(3).flatMap { $0 }
    #expect(pages.allSatisfy { $0.since ?? 0 > Fix.now - 1000 }, "\(pages)")
  }

  /// The list went down to a second when it was left. Whom the person follows since is missing from there on, though the
  /// store may hold some of their posts for Home: the timeline says so. Opened for the first time, it begins with the
  /// sync's window, and nothing is missing.
  @Test func openedAgainItSaysWhatIsMissingDownToWhereItsListWas() async throws {
    let carol = Fix.authors[2]
    let bed = try World.make()
    await bed.discoverAndStart()
    await bed.open(.home(of: World.person.publicKey)).close()
    let first = await bed.side
    #expect(first.gaps.isEmpty)
    bed.network.store([World.contactList(Array(Fix.authors[0...2]), at: Fix.now)], on: Fix.bootA)
    await bed.advance(by: .minutes(16))
    let depth = Fix.now - 3000
    _ = await bed.sync.openTimeline(.home(of: World.person.publicKey), shownDownTo: depth)
    await bed.settle()
    let state = await bed.side
    let start = try #require(await bed.sync.side?.machine?.windowStart)
    #expect(state.homeFloor == depth && depth < start)
    #expect(state.gaps == [depth...(start - 1)], "of \(carol.publicKey.hex.prefix(8)) alone")
    #expect(state.authorsWithGaps == 1)
  }

  /// No relay has their follow list yet: their own posts show, the state says what is missing, and the list is asked for
  /// again when the app or the network path comes back.
  @Test(arguments: [false, true])
  func aFollowListNoRelayHadIsAskedForAgain(byPath: Bool) async throws {
    let bob = Fix.authors[1]
    let bed = try World.make(notes: [Fix.relayB: Fix.notes(bob, count: 2)], hasPersonsList: false)
    await bed.discoverAndStart()
    let timeline = await bed.open(.home(of: World.person.publicKey))
    #expect(await timeline.authors() == [World.person.publicKey])
    #expect(await bed.side.discovery.missesFollowList)
    bed.network.store([World.contactList([Fix.authors[0], bob])], on: Fix.bootA)
    if byPath {
      await bed.sync.setNetworkPath(NetworkPathStatus(available: true, isExpensive: true))
    } else {
      await bed.sync.setForeground(false)
      await bed.settle()
      await bed.sync.setForeground(true)
    }
    await bed.settle()
    #expect(Set(await timeline.authors() ?? []) == Set([World.person, Fix.authors[0], bob].map(\.publicKey)))
    #expect(try bed.stored(Filter(authors: [bob.publicKey], kinds: [1])).count == 2)
    let discovery = await bed.side.discovery
    #expect(!discovery.missesFollowList && discovery.followsChanges == 1)
    let lists = { bed.asked(Fix.bootA).joined().count { $0.kinds?.contains(3) == true } }
    let asked = lists()
    await bed.sync.setForeground(false)
    await bed.sync.setForeground(true)
    await bed.settle()
    #expect(lists() == asked, "found, it is not asked for again")
  }

  /// Their list is asked for again with a pull; the change reaches the plan at once, and the list counts it.
  @Test func aNewFollowOfThatPersonIsTakenOver() async throws {
    let carol = Fix.authors[2]
    let bed = try World.make(notes: [Fix.relayC: Fix.notes(carol, count: 1)])
    await bed.discoverAndStart()
    let timeline = await bed.open(.home(of: World.person.publicKey))
    bed.network.store([World.contactList(Array(Fix.authors[0...2]), at: Fix.now)], on: Fix.bootA)
    await bed.advance(by: .minutes(16))
    let answers = await timeline.pull()
    #expect(await spin(until: { await bed.sync.side?.calls.resumesAsked == 1 }))
    await bed.settle()
    var heard = 0
    for await _ in answers { heard += 1 }
    #expect(heard > 0, "the pull ended without hearing of an answer")
    await bed.settle()
    #expect(await bed.side.discovery.followsChanges == 1)
    #expect(await timeline.authors()?.contains(carol.publicKey) == true)
    #expect(try bed.stored(Filter(authors: [carol.publicKey], kinds: [1])).count == 1)
    #expect(await bed.state.discovery.followsChanges == 0, "the account's own list is as it was")
  }

  /// Home comes first: what it takes over from the timeline's relays, sessions included, leaves the timeline whole.
  @Test func bothGoOnWhenHomeTakesOverARelay() async throws {
    let bob = Fix.authors[1]
    let bed = try World.make()
    await bed.discoverAndStart()
    _ = await bed.open(.home(of: World.person.publicKey))
    let list = Fix.account.sign(
      createdAt: Fix.now, kind: 3, tags: Fix.authors[0...1].map { ["p", $0.publicKey.hex] }, content: "")
    bed.network.store([list], on: Fix.bootA)
    await bed.advance(by: .minutes(16))
    let pull = Task { await bed.sync.refresh() }
    #expect(await spin(until: { await bed.sync.calls.resumesAsked == 1 }))
    await bed.settle()
    _ = await pull.value
    await bed.settle()
    #expect(await bed.sync.sessions[Fix.relayB] == .outbox, "the session has Home's role now")
    #expect(bed.streams(Fix.relayB).count >= 2, "Home's stream and the timeline's")
    let live = bob.sign(createdAt: Fix.now + 1000, kind: 1, content: "live")
    await bed.publish(live, on: Fix.relayB)
    #expect(try bed.store.event(id: live.id) != nil)
    #expect(await bed.side.gaps.isEmpty)
    #expect(await bed.state.gaps.isEmpty)
  }

  // MARK: - A hashtag

  @Test func aHashtagIsReadFromTheAccountsReadRelaysByAnyone() async throws {
    let (one, two) = (World.tagged(Fix.now - 100), World.tagged(Fix.now - 200))
    let other = World.tagged(Fix.now - 150, "other")
    let bed = try World.make(
      notes: [Fix.own: [one, other], Fix.relayC: [two], Fix.relayB: [World.tagged(Fix.now - 50)]],
      reads: [Fix.own, Fix.relayC])
    await bed.discoverAndStart()
    let timeline = await bed.open(.hashtag("nostr"))
    #expect(await timeline.authors() == nil)
    let tag = Filter(kinds: [1], tagValues: ["t": ["nostr"]])
    #expect(try bed.stored(tag) == [one.id, two.id], "a relay the account does not read is not asked")
    #expect(try bed.store.event(id: other.id) == nil)
    let live = World.tagged(Fix.now)
    await bed.publish(live, on: Fix.relayC)
    #expect(try bed.store.event(id: live.id) != nil)
    let state = await bed.side
    #expect(state.gaps.isEmpty && state.homeFloor != nil)
    // On the wire and in the store it is the hashtag, never an author.
    for relay in [Fix.own, Fix.relayC] {
      let sent = bed.asked(relay).flatMap { $0 }.filter { !$0.tagValues.isEmpty }
      #expect(
        !sent.isEmpty && sent.allSatisfy { $0.authors == nil && $0.kinds == [1] && $0.tagValues == tag.tagValues })
      let shapes = try bed.store.filterShapes(relay: relay, account: Fix.account.publicKey)
      #expect(shapes.contains(tag.shape))
      #expect(try !bed.store.completedIntervals(relay: relay, shape: tag.shape, account: Fix.account.publicKey).isEmpty)
    }
    #expect(await bed.state.gaps.isEmpty)
    await timeline.close()
    await bed.settle()
    #expect(!bed.streams(Fix.own).contains { $0.contains { !$0.tagValues.isEmpty } })
  }

  /// The user learns that somebody's posts may be missing.
  @Test func aRelayTheHashtagIsNotReadFromIsNamed() async throws {
    let bed = try World.make(reads: [Fix.own, Fix.relayC], configure: [Fix.relayC: { $0.maxSubscriptions = 1 }])
    bed.fetcher.set(RelayInformationDocument(maxSubscriptions: 1), for: Fix.relayC)
    await bed.discoverAndStart()
    _ = await bed.open(.hashtag("nostr"))
    let state = await bed.side
    #expect(state.plan?.relays == [Fix.own] && state.leftOut == [Fix.relayC: .noRoom], "\(state.leftOut)")
    #expect(await bed.state.leftOut.isEmpty)
  }

  /// Anybody may have written to the relay that said nothing: no other relay stands in for it, so it is named. A marker
  /// would offer to load what the relay does not give.
  @Test func aRelayThatRefusesTheHashtagIsNamed() async throws {
    let bed = try World.make(
      notes: [Fix.own: [World.tagged(Fix.now - 100)], Fix.relayC: [World.tagged(Fix.now - 200)]],
      reads: [Fix.own, Fix.relayC], configure: [Fix.relayC: { $0.refuseAllReason = "error: busy" }])
    await bed.discoverAndStart()
    _ = await bed.open(.hashtag("nostr"))
    await bed.advance(by: .seconds(200))
    let state = await bed.side
    #expect(state.gaps.isEmpty && state.authorsWithGaps == 1, "\(state.gaps)")
    #expect(state.leftOut == [Fix.relayC: .unrouted(.unreachable)], "\(state.leftOut)")
    let shape = Filter(kinds: [1], tagValues: ["t": ["nostr"]]).shape
    #expect(try bed.store.completedIntervals(relay: Fix.relayC, shape: shape, account: Fix.account.publicKey).isEmpty)
  }

  /// A relay that returns fewer posts than asked for and says nothing of it: the older ones are a gap, which a tap on
  /// its marker fills.
  @Test func aBusyHashtagHasAGapThatATapFills() async throws {
    let posts = (0..<30).map { World.tagged(Fix.now - 10 - Int64($0) * 20) }
    let bed = try World.make(notes: [Fix.own: posts], configure: [Fix.own: { $0.silentCap = 4 }])
    await bed.discoverAndStart()
    let timeline = await bed.open(.hashtag("nostr"))
    let gap = try #require(await bed.side.gaps.first)
    #expect(await bed.state.gaps.isEmpty, "not one of Home's")
    let load = Task { await timeline.fillGap(gap, end: .newer) }
    #expect(await spin(until: { await bed.sync.side?.calls.gapFillsAsked == 1 }))
    await bed.settle()
    #expect(await load.value.failure == nil)
    #expect(try bed.stored(Filter(kinds: [1], tagValues: ["t": ["nostr"]])).count == 30)
    #expect(await bed.side.gaps.isEmpty)
  }

}

/// Beside Home.
extension SyncShellSideTests {
  /// Home's stream takes one of the relay's two subscriptions and its pages the other.
  @Test func aRelayWithoutASubscriptionToSpareIsLeftToHome() async throws {
    let bed = try World.make(configure: [Fix.relayA: { $0.maxSubscriptions = 2 }])
    bed.fetcher.set(RelayInformationDocument(maxSubscriptions: 2), for: Fix.relayA)
    await bed.discoverAndStart()
    _ = await bed.open(.home(of: World.person.publicKey))
    #expect(await bed.sync.side?.machine?.cannotServe[Fix.relayA] != nil)
    #expect(await bed.sync.side?.requests.values.contains(Fix.relayA) == false)
    #expect(await bed.sync.machine?.cannotServe.isEmpty == true)
  }

  /// The relay takes short messages, so the stream for the person's four follows is two requests. Home holds one
  /// subscription there and needs one for its pages: with three in all the second would take that one.
  @Test(arguments: [3, 4])
  func aStreamThatWouldTakeHomesLastSubscriptionStaysAway(subscriptions: Int) async throws {
    let lists = Fix.authors.map { author in
      author.sign(createdAt: Fix.now - 3000, kind: 10_002, tags: [["r", Fix.relayA.string, "write"]], content: "")
    }
    let follows = World.contactList(Fix.authors, at: Fix.now - 3000)
    let bed = try World.make(
      notes: [Fix.bootA: lists + [follows]], configure: [Fix.relayA: { $0.maxSubscriptions = subscriptions }])
    bed.fetcher.set(
      RelayInformationDocument(maxSubscriptions: subscriptions, maxMessageLength: 340), for: Fix.relayA)
    await bed.discoverAndStart()
    _ = await bed.open(.home(of: World.person.publicKey))
    let machine = try #require(await bed.sync.side?.machine)
    #expect(await bed.sync.machine?.streamRequests(on: Fix.relayA) == 1)
    let streams = await bed.sync.side?.requests.values.count { $0 == Fix.relayA }
    if subscriptions == 3 {
      #expect(machine.cannotServe[Fix.relayA] != nil && streams == 0)
      #expect(await bed.side.plan?.unrouted[.cannotServe]?.count == 4)
    } else {
      #expect(machine.cannotServe.isEmpty && machine.streamRequests(on: Fix.relayA) == 2 && streams == 1)
    }
  }

  @Test func retentionWaitsForBothAndNeitherClaimsWhatItEvicted() async throws {
    let bob = Fix.authors[1]
    let notes = Fix.notes(bob, count: 3)
    let bed = try World.make(notes: [Fix.relayB: notes])
    await bed.discoverAndStart()
    let timeline = await bed.open(.home(of: World.person.publicKey))
    let policy = RetentionPolicy(before: Fix.now + 1, accounts: [Fix.account.publicKey])
    await bed.sync.requestRetention(policy)
    await bed.settle()
    #expect(try bed.stored(Filter(authors: [bob.publicKey], kinds: [1])).isEmpty, "evicted")
    let covered = try #require(await bed.sync.side?.machine?.coverage.covered(bob.publicKey, on: Fix.relayB))
    #expect(notes.allSatisfy { note in !covered.contains { $0.contains(note.createdAt) } }, "\(covered)")
    #expect(await bed.side.gaps.isEmpty == false, "what was evicted can be asked for again")
    await timeline.close()
  }

  @Test func theAppInTheBackgroundPausesBoth() async throws {
    let bed = try World.make()
    await bed.discoverAndStart()
    _ = await bed.open(.home(of: World.person.publicKey))
    await bed.sync.setForeground(false)
    await bed.settle()
    #expect(await bed.side.paused == .background)
    #expect(await bed.sync.side?.requests.isEmpty == true)
    let missed = Fix.authors[1].sign(createdAt: Fix.now + 20, kind: 1, content: "missed")
    bed.network.store([missed], on: Fix.relayB)
    await bed.advance(by: .seconds(60))
    await bed.sync.setForeground(true)
    await bed.settle()
    #expect(try bed.store.event(id: missed.id) != nil)
    let state = await bed.side
    #expect(state.paused == nil && state.gaps.isEmpty)
  }
}
