import FakeRelay
import NostrCrypto
import NostrKit
import NostrTestSupport
import RelayCore
import RelayPool
import Store
import StoreCore
import SyncCore
import Testing

@testable import Sync

/// "My relays only" (docs/spec.md, "Relays and data"): whatever a screen wants to read, nothing but the account's own
/// read relays is opened or asked. Every other relay here has what is looked for.
@Suite(.serialized, .hangCap)
struct SyncShellOwnRelaysTests {
  typealias Fix = SyncFixtures
  typealias Outbox = SyncShellOutboxTests
  typealias Message = SyncShellMessageTests

  /// The account reads `own` and `second`, and writes to `own` and relay B.
  static let second = RelayURL("wss://second.example.com")
  static let readRelays: Set<RelayURL> = [Fix.own, second]
  static let list = Fix.account.sign(
    createdAt: Fix.now - 5000, kind: 10_002,
    tags: [["r", Fix.own.string], ["r", second.string, "read"], ["r", Fix.relayB.string, "write"]], content: "")
  static let follow = Fix.authors[0]
  static let stranger = Fix.authors[1]
  /// The follow writes to relay A and reads relay C.
  static let followList = follow.sign(
    createdAt: Fix.now - 4000, kind: 10_002,
    tags: [["r", Fix.relayA.string, "write"], ["r", Fix.relayC.string, "read"]], content: "")
  static let followNotes = Fix.notes(follow, count: 4)

  /// `knows`: this device has the account's lists already. `own`: what the own relays hold beside the account's follows.
  static func world(
    store: GRDBStore? = nil, knows: Bool = true, own: [Event] = [],
    configure: @escaping (inout FakeRelayConfig) -> Void = { _ in }
  ) throws -> SyncTestBed {
    var settings = Fix.settings
    settings.mode = .ownRelays
    settings.bootstrapRelays.append(Outbox.index.string)
    let account = Fix.accountEvents(follows: [follow]).filter { $0.kind != 10_002 }
    let everything = account + [list, followList] + followNotes
    let others = [Fix.bootA, Fix.bootB, Outbox.index, Fix.relayA, Fix.relayB, Fix.relayC, Message.inbox]
    let relays =
      others.map { Fix.relay($0, everything) }
      + readRelays.sorted().map {
        Fix.relay($0, account + own, configure: configure)
      }
    let bed = try SyncTestBed(account: Fix.account.publicKey, settings: settings, relays: relays, store: store)
    if knows { try keep([list, account[1]], in: bed) }
    return bed
  }

  static func keep(_ events: [Event], in bed: SyncTestBed) throws {
    _ = try bed.store.insert(try events.map { try #require(VerifiedEvent(verifying: $0)) }, from: nil)
  }

  static func opened(_ bed: SyncTestBed) -> Set<RelayURL> {
    Set(bed.transport.actions.compactMap { if case .open(_, let url) = $0 { RelayURL(url) } else { nil } })
  }

  /// What each relay was asked for.
  static func requests(_ bed: SyncTestBed) -> [RelayURL: [Filter]] {
    var sockets: [Int: RelayURL] = [:]
    var requests: [RelayURL: [Filter]] = [:]
    for action in bed.transport.actions {
      switch action {
      case .open(let socket, let url): sockets[socket] = RelayURL(url)
      case .send(let socket, let text):
        guard let relay = sockets[socket], case .req(_, let filters)? = try? ClientMessage(json: Array(text.utf8))
        else { continue }
        requests[relay, default: []] += filters
      default: continue
      }
    }
    return requests
  }

  static func start(_ bed: SyncTestBed) async {
    await bed.sync.launch()
    await bed.settle()
    await bed.sync.startHome()
    await bed.settle()
  }

  @discardableResult static func end(_ spec: QuerySpec, in bed: SyncTestBed) async -> QueryEnd? {
    await QueryWorld.ended(await QueryWorld.read(spec, in: bed), in: bed)
  }

  /// An answer that takes the network's turns.
  static func answer<Value: Sendable>(
    in bed: SyncTestBed, _ work: @escaping @Sendable (Sync) async -> Value
  ) async -> Value {
    await SyncAnswer.wait(in: bed, work)
  }

  /// A launch, a profile, a post's detail with a quoted post, a hashtag, mentions and a pull to refresh, on a device that
  /// knows where everybody writes and reads.
  @Test func nothingButTheOwnRelaysIsReadByAnyScreen() async throws {
    let bed = try Self.world()
    try Self.keep([Self.followList], in: bed)
    await Self.start(bed)
    #expect(await bed.sync.homeAuthors() == [Self.follow.publicKey, Fix.account.publicKey])

    let person = Self.follow.publicKey
    let post = try #require(Self.followNotes.first)
    await Self.end(QuerySpec(authors: [person], kinds: [0, 3, 10_002], pages: 1, recordsCoverage: false), in: bed)
    #expect(await Self.end(QueryWorld.spec(Self.follow), in: bed) == .complete)
    _ = await Self.answer(in: bed) { await $0.lookUpProfiles([person, Self.stranger.publicKey]) }

    var replies = QuerySpec(authors: [], kinds: [1, 5], tags: ["e": [post.id.hex]], pages: 1, recordsCoverage: false)
    replies.recipients = [person]
    await Self.end(replies, in: bed)
    let hints = [post.postName: NoteHints(explicit: [Fix.relayA.string, Fix.bootA.string], author: person)]
    let quoted = await Self.answer(in: bed) { await $0.lookUpNotes([post.postName], hints: hints, tapped: true) }
    #expect(quoted == NoteLookupResult(notFound: [post.postName]))

    await Self.end(QuerySpec(authors: [], kinds: [1], tags: ["t": ["nostr"]]), in: bed)
    var mentions = QuerySpec(authors: [], kinds: [1], tags: ["p": [Fix.account.publicKey.hex]])
    mentions.relays = [Fix.own, Fix.relayC]
    #expect(await Self.end(mentions, in: bed) == .complete)
    mentions.relays = [Fix.relayC, Fix.bootA]
    #expect(await Self.end(mentions, in: bed) == .partial([.noRelay]))
    _ = await Self.answer(in: bed) { await $0.refresh() }

    #expect(Self.opened(bed) == Self.readRelays)
    #expect(Set(Self.requests(bed).keys) == Self.readRelays)
    #expect(try Self.followNotes.allSatisfy { try bed.store.event(id: $0.id) == nil })
    #expect(await bed.state.gaps.isEmpty, "what they do not have is no gap")
  }

  /// What a zap reads: the receiver's newest profile and the relays they read, the receipts under a post, and those in
  /// Mentions. The other relays have a newer profile and a receipt that the own ones lack.
  @Test func whatAZapReadsIsReadFromTheOwnRelays() async throws {
    let (person, post) = (Self.follow.publicKey, try #require(Self.followNotes.first))
    let mine = Self.stranger.sign(
      createdAt: Fix.now - 20, kind: 9_735, tags: [["p", Fix.account.publicKey.hex]], content: "")
    let theirs = Self.stranger.sign(
      createdAt: Fix.now - 10, kind: 9_735, tags: [["p", person.hex], ["e", post.id.hex]], content: "")
    let profile = Self.follow.sign(createdAt: Fix.now - 5, kind: 0, content: #"{"lud16":"a@example.com"}"#)
    let bed = try Self.world(own: [mine])
    try Self.keep([Self.followList], in: bed)
    for relay in [Fix.bootA, Fix.bootB, Outbox.index, Fix.relayA, Fix.relayB, Fix.relayC] {
      bed.network.store([mine, theirs, profile], on: relay)
    }
    await Self.start(bed)

    await Self.end(QuerySpec(authors: [person], kinds: [0, 10_002], pages: 1, recordsCoverage: false), in: bed)
    var receipts = QuerySpec(
      authors: [], kinds: [9_735], tags: ["e": [post.id.hex]], pages: 1, recordsCoverage: false)
    receipts.recipients = [person]
    #expect(await Self.end(receipts, in: bed) == .complete)
    for relay in Self.readRelays {
      var mentions = QuerySpec(
        authors: [], kinds: [1, 6, 7, 9_735], tags: ["p": [Fix.account.publicKey.hex]])
      mentions.relays = [relay]
      #expect(await Self.end(mentions, in: bed) == .complete)
    }

    #expect(Self.opened(bed) == Self.readRelays)
    #expect(Set(Self.requests(bed).keys) == Self.readRelays)
    #expect(try bed.store.event(id: mine.id) == mine)
    #expect(try bed.store.event(id: theirs.id) == nil && bed.store.event(id: profile.id) == nil)
  }

  /// Something new that opens a session and sends a request without knowing of the mode is held all the same, also on a
  /// session that is open for something else.
  @Test func aRequestThatDoesNotKnowTheModeIsHeldToo() async throws {
    let bed = try Self.world()
    await Self.start(bed)
    #expect(await !bed.sync.ensureQuerySession(Fix.relayA))
    #expect(await !bed.sync.ensureSession(Fix.relayA, role: .outbox))
    #expect(await bed.sync.ensureQuerySession(Fix.relayB, for: .writing))
    let posts = RequestSpec(id: RequestID("new-1"), mode: .fetch, filters: [Filter(kinds: [1])])
    let key = SessionKey(relay: Fix.relayB, account: Fix.account.publicKey)
    #expect(await !bed.sync.pool.submit(posts, to: key))
    await bed.settle()
    #expect(Self.requests(bed)[Fix.relayB] == nil)
  }

  /// A device without the account's relay list: the bootstrap relays, the index relay among them, are asked for it and
  /// for nothing else.
  @Test func aNewDeviceAsksTheBootstrapRelaysForTheRelayListAlone() async throws {
    let bed = try Self.world(knows: false)
    await Self.start(bed)
    let list = Filter(authors: [Fix.account.publicKey], kinds: [10_002], limit: 1)
    let requests = Self.requests(bed)
    for relay in [Fix.bootA, Fix.bootB, Outbox.index] { #expect(requests[relay] == [list], "\(relay)") }
    #expect(Self.opened(bed) == Self.readRelays.union([Fix.bootA, Fix.bootB, Outbox.index]))
    #expect(await bed.sync.homeAuthors()?.contains(Self.follow.publicKey) == true)
    let sessions = await bed.sync.sessions
    #expect(Set(sessions.keys) == Self.readRelays, "a bootstrap relay stayed open")
  }

  /// Another app wrote a list that names no relay to read from. Its relay of before is read until a discovery is through,
  /// and that one is not thrown away for it, time after time.
  @Test func aListWithoutAReadRelayIsTaken() async throws {
    let bed = try Self.world()
    await Self.start(bed)
    let list = Fix.account.sign(
      createdAt: Fix.now, kind: 10_002, tags: [["r", Fix.own.string, "write"]], content: "")
    try await bed.sync.publish(list)
    await bed.settle()
    await bed.advance(by: .minutes(1))
    #expect(await bed.state.discovery.account?.ownReadRelays == [])
    #expect(await !bed.state.notes.contains(.backgroundDiscoveryCutShort))
    let asked = Self.requests(bed).filter { !Self.readRelays.contains($0.key) }.values.joined()
    #expect(!asked.isEmpty && asked.allSatisfy { $0.kinds == [10_002] && $0.authors == [Fix.account.publicKey] })
  }

  /// A follow made here: written to the write relays and the index relay, and the person is read from the own read relays.
  /// The write relays are asked for the account's own lists alone, the index relay for nothing.
  @Test func aNewFollowIsReadFromTheOwnRelays() async throws {
    let note = Fix.notes(Self.stranger, count: 1)
    let bed = try Self.world(own: note)
    await Self.start(bed)
    #expect(try bed.store.event(id: note[0].id) == nil)
    let follows = Fix.account.sign(
      createdAt: Fix.now, kind: 3, tags: [Self.follow, Self.stranger].map { ["p", $0.publicKey.hex] }, content: "")
    try await bed.sync.publish(follows)
    await bed.settle()
    #expect(Outbox.holds(Fix.relayB, follows, in: bed) && Outbox.holds(Outbox.index, follows, in: bed))
    #expect(try bed.store.event(id: note[0].id) == note[0])
    let requests = Self.requests(bed)
    #expect(Set(requests.keys) == Self.readRelays.union([Fix.relayB]))
    #expect(requests[Fix.relayB]?.allSatisfy(Self.isForOwnLists) == true)
  }

  static func isForOwnLists(_ filter: Filter) -> Bool {
    filter.authors == [Fix.account.publicKey] && filter.kinds.map { Set($0).isSubset(of: [0, 3, 10_002]) } == true
  }

  /// Where somebody reads is asked of the own relays. Unknown there, a reply goes to the own write relays alone, whatever
  /// relay its `p` tag names; known, it goes there as well.
  @Test(arguments: [false, true]) func aReplyGoesWhereItsReceiverReadsWhenTheOwnRelaysKnow(isKnown: Bool) async throws {
    let bed = try Self.world(own: isKnown ? [Self.followList] : [])
    let reply = Fix.account.sign(
      createdAt: Fix.now, kind: 1, tags: [["p", Self.follow.publicKey.hex, Fix.relayA.string]], content: "hello")
    try await bed.sync.publish(reply)
    await bed.settle()
    let others = [Fix.bootA, Fix.bootB, Outbox.index, Fix.relayA, Fix.relayC]
    #expect(Outbox.holds(Fix.own, reply, in: bed) && Outbox.holds(Fix.relayB, reply, in: bed))
    #expect(others.filter { Outbox.holds($0, reply, in: bed) } == (isKnown ? [Fix.relayC] : []))
    #expect(Set(Self.requests(bed).keys).isSubset(of: Self.readRelays))
  }

  @Test func whereSomebodyTakesMessagesIsAskedOfTheOwnRelays() async throws {
    let bed = try Self.world(own: [Message.list(of: Self.stranger, Message.inbox)])
    await Self.start(bed)
    #expect(await Message.relays(of: Self.stranger, in: bed) == [Message.inbox])
    #expect(await Message.relays(of: Self.follow, in: bed) == [])
    #expect(Set(Self.requests(bed).keys) == Self.readRelays)
  }

  /// The exceptions: a search where the user sends it, messages where the account takes them, and the newest list, before
  /// a change to it, on the write relays and the index relays the change goes to.
  @Test func searchesMessagesAndAChangeGoWhereTheyHaveTo() async throws {
    let bed = try Self.world()
    try Self.keep([Message.list(of: Fix.account, Message.inbox)], in: bed)
    await Self.start(bed)
    var search = QuerySpec(authors: [], kinds: [1], search: "words", pages: 1, recordsCoverage: false)
    search.relays = [Fix.relayC]
    #expect(await Self.end(search, in: bed) == .complete)
    var wraps = QuerySpec(authors: [], kinds: [1_059], tags: ["p": [Fix.account.publicKey.hex]])
    wraps.relays = [Message.inbox, Fix.relayA]
    #expect(await Self.end(wraps, in: bed) == .complete)
    let newest = await Self.answer(in: bed) { await $0.newest(.follows) }
    guard case .newest = newest else { return #expect(Bool(false), "\(newest)") }
    let requests = Self.requests(bed)
    #expect(Set(requests.keys) == Self.readRelays.union([Fix.relayC, Message.inbox, Fix.relayB, Outbox.index]))
    #expect(requests[Fix.relayC]?.allSatisfy { $0.search == "words" } == true)
    #expect(requests[Message.inbox]?.allSatisfy { $0.kinds == [1_059] } == true)
    for relay in [Fix.relayB, Outbox.index] {
      #expect(requests[relay]?.allSatisfy { $0.kinds == [3] && $0.authors == [Fix.account.publicKey] } == true)
    }
  }

  /// Switched on after posts came from the follows' relays: they stay, and what the own relays lack makes no gap.
  @Test func switchingTheModeKeepsWhatIsStored() async throws {
    let store = try GRDBStore()
    let first = try SyncWorld.make(notes: [0: Self.followNotes], store: store)
    await first.discoverAndStart()
    #expect(try Self.followNotes.allSatisfy { try store.event(id: $0.id) != nil })
    await first.sync.stop()
    let second = try Self.world(store: store)
    await Self.start(second)
    #expect(try Self.followNotes.allSatisfy { try store.event(id: $0.id) != nil })
    #expect(await second.state.gaps.isEmpty)
    #expect(Self.opened(second) == Self.readRelays.union([Fix.relayB]))
    #expect(Self.requests(second)[Fix.relayB]?.allSatisfy(Self.isForOwnLists) == true)
  }

  // MARK: - Who is missing

  /// Of three follows one wrote to an own relay lately, one long ago, and one only elsewhere.
  @Test func theFollowsWithoutARecentPostOnTheOwnRelaysAreKnown() async throws {
    let (recent, old, elsewhere) = (Self.follow, Fix.authors[1], Fix.authors[2])
    let posts =
      Fix.notes(recent, count: 60, step: 7200) + Fix.notes(old, count: 1, newest: Fix.now - 31 * 86_400)
    let bed = try Self.world(own: posts)
    bed.network.store(Fix.notes(elsewhere, count: 2), on: Fix.relayA)
    let follows = Fix.account.sign(
      createdAt: Fix.now - 10, kind: 3, tags: [recent, old, elsewhere].map { ["p", $0.publicKey.hex] }, content: "")
    try Self.keep([follows], in: bed)
    await Self.start(bed)
    let missing = await Self.answer(in: bed) { await $0.unseenFollows() }
    #expect(missing == [old.publicKey, elsewhere.publicKey])
    #expect(Self.opened(bed) == Self.readRelays)
  }

  /// A relay that says nothing may have their posts: no number then.
  @Test func aSilentOwnRelayLeavesItUnknownWhoIsMissing() async throws {
    let bed = try Self.world { $0.neverAnswer = $0.url == Self.second }
    await Self.start(bed)
    let missing = await Self.answer(in: bed) { await $0.unseenFollows() }
    #expect(missing == nil)
  }
}

/// Calls of the shell that return only once the fake relays answered.
enum SyncAnswer {
  static func wait<Value: Sendable>(
    in bed: SyncTestBed, _ work: @escaping @Sendable (Sync) async -> Value
  ) async -> Value {
    let done = Done()
    let sync = bed.sync
    let task = Task {
      let value = await work(sync)
      await done.set()
      return value
    }
    while await !done.isSet, !Task.isCancelled {
      await bed.settle()
      if await !done.isSet { await bed.advance(by: .seconds(1)) }
      await Task.yield()
    }
    return await task.value
  }

  private actor Done {
    private(set) var isSet = false
    func set() { isSet = true }
  }
}
