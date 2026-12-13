import AstrenzaCore
import NostrKit
import RelayCore
import StoreCore
import SyncCore

// Debug builds only (decision 0002, M2b-6b), like the modules it uses.
#if DEBUG
  /// An in-memory store that remembers every event it inserted, in write order (not duplicates or superseded
  /// replaceable events): the world loop's version of the sync's `storedEvents()` feed.
  public struct RecordingStore: SyncStore {
    public var base = InMemoryStore()
    public private(set) var inserted: [Event] = []

    public init() {}

    public mutating func insert(_ events: [VerifiedEvent], from relay: RelayURL?) throws -> InsertResult {
      let result = base.insert(events, from: relay)
      let ids = Set(result.inserted)
      inserted += events.lazy.filter { ids.contains($0.id) }.map(\.event)
      return result
    }

    /// Writes events without recording them: what an earlier session left in the store.
    public mutating func preload(_ events: [Event]) {
      _ = base.insert(events.compactMap(VerifiedEvent.init(verifying:)), from: nil)
    }

    public func events(matching filter: Filter) throws -> [Event] { base.events(matching: filter) }
    public func event(id: EventID) throws -> Event? { base.event(id: id) }
    public func relays(seen id: EventID) throws -> Set<RelayURL> { base.relays(seen: id) }

    public mutating func recordFilterShape(_ shape: FilterShape, relay: RelayURL, account: PublicKey) throws {
      try base.recordFilterShape(shape, relay: relay, account: account)
    }

    public func filterShapes(relay: RelayURL, account: PublicKey) throws -> Set<FilterShape> {
      try base.filterShapes(relay: relay, account: account)
    }

    public mutating func recordCompleted(_ interval: CoverageInterval, account: PublicKey) throws {
      try base.recordCompleted(interval, account: account)
    }

    public func completedIntervals(relay: RelayURL, shape: FilterShape, account: PublicKey) throws
      -> [ClosedRange<Int64>]
    {
      try base.completedIntervals(relay: relay, shape: shape, account: account)
    }

    public mutating func withdrawCompleted(_ interval: CoverageInterval, account: PublicKey) throws {
      try base.withdrawCompleted(interval, account: account)
    }
  }

  /// A seeded home history and what happens to it while the timeline is shown (decision 0002, M2b-6b real-data
  /// workload). Drawn from its own derived generator, so adding draws elsewhere never changes a seed's plan (its
  /// fingerprint is pinned by a test).
  ///
  /// Three relays hold the posts of nine throwaway authors from the last two hours (notes of varied length, media with
  /// and without `dim`, links, quotes, content warnings, reposts). The store already holds the older part of relay A's
  /// history (an earlier session), so the first page comes from the store. Relay C is unreachable at first, so its
  /// history arrives between shown posts while the timeline is read. Relay B goes away for a few seconds while its
  /// authors post more than its resume fetches, which leaves a gap row in the middle of the timeline (UX-3); the oldest
  /// hour of the window is a gap row below the history. Meanwhile authors post new notes, delete some of
  /// their posts (and one author tries to delete another's), and profiles are stored, some replacing older ones.
  public struct HomeWorldPlan: Sendable {
    public enum Action: Hashable, Sendable {
      /// A relay publishes the event (a live note or a deletion).
      case publish(Event, relays: [RelayURL])
      /// The app stores a looked-up profile.
      case storeProfile(Event)
      /// A note reaches the store from a lookup (a repost's target that was not stored when the repost arrived).
      case storeTarget(Event)
      /// The relay becomes reachable.
      case reachable(RelayURL)
      /// The relay becomes unreachable and drops its connection (an outage).
      case outage(RelayURL)
    }

    public struct Timed: Hashable, Sendable {
      /// Virtual milliseconds from the start.
      public let at: Int64
      public let action: Action
    }

    public static let authors = (0..<9).map { TestSigner(label: "home-world-author-\($0)") }
    /// An author nobody here follows: the target of a repost, looked up and stored only later.
    public static let stranger = TestSigner(label: "home-world-stranger")
    public static let relays = ["wss://home-a.example", "wss://home-b.example", "wss://home-c.example"].map(
      RelayURL.init)
    /// The relay of each author (by index into `relays`).
    public static let relayOfAuthor = [0, 0, 0, 0, 1, 1, 1, 2, 2]
    /// Virtual milliseconds the plan runs.
    public static let duration: Int64 = 60_000

    public let seed: UInt64
    /// Posts each relay holds at the start.
    public let history: [RelayURL: [Event]]
    /// Events an earlier session stored: the older part of relay A's history and some profiles.
    public let preloaded: [Event]
    /// What happens, in time order.
    public let timeline: [Timed]

    public init(seed: UInt64) {
      self.seed = seed
      var random = SeededRandom(seed: seed).fork(0x6B_6B)
      var history: [RelayURL: [Event]] = [:]
      let posts = Self.historyPosts(&random)
      for (index, authorPosts) in posts.enumerated() {
        history[Self.relays[Self.relayOfAuthor[index]], default: []] += authorPosts
      }
      // Older posts on relays B and C, older than the first page: an older page appended below the last row.
      for index in 4..<Self.authors.count {
        for step in 0..<2 {
          let createdAt = World.epoch - 7_300 - Int64(step) * 900 - random.int64(in: 0...600)
          let note = Self.authors[index].sign(
            createdAt: createdAt, kind: 1,
            content: Self.text(lines: Int(random.int64(in: 1...6)), label: "older \(index)-\(step)", &random))
          history[Self.relays[Self.relayOfAuthor[index]], default: []].append(note)
        }
      }
      self.history = history
      var preloaded = (history[Self.relays[0]] ?? []).filter { $0.createdAt < World.epoch - 3_600 }
      var timeline: [Timed] = []
      for index in 0..<3 {
        let author = Self.authors[index]
        preloaded.append(
          author.sign(createdAt: World.epoch - 86_400, kind: 0, content: "{\"name\":\"earlier \(index)\"}"))
      }
      self.preloaded = preloaded
      Self.addLive(&timeline, posts: posts, &random)
      var outageRandom = SeededRandom(seed: seed).fork(0x6C_6C)
      Self.addOutage(&timeline, &outageRandom)
      timeline.append(
        Timed(at: random.int64(in: 2_000...6_000), action: .reachable(Self.relays[2])))
      self.timeline = timeline.sorted { ($0.at, "\($0.action)") < ($1.at, "\($1.action)") }
    }

    /// Twelve history posts per author over the last two hours. The notes are drawn first; then the quotes and reposts
    /// take their targets from every other author's notes.
    private static func historyPosts(_ random: inout SeededRandom) -> [[Event]] {
      var rolls: [[(createdAt: Int64, roll: Int64)]] = []
      for _ in authors {
        rolls.append(
          (0..<12).map { step in
            (World.epoch - 60 - Int64(step) * 600 - random.int64(in: 0...540), random.int64(in: 0...99))
          })
      }
      var posts: [[Event?]] = rolls.map { $0.map { _ in nil } }
      var notes: [Event] = []
      for (index, author) in authors.enumerated() {
        for (step, drawn) in rolls[index].enumerated() where !(drawn.roll < 10 || (40..<45).contains(drawn.roll)) {
          let note = post(author, createdAt: drawn.createdAt, roll: drawn.roll, at: (index, step), &random)
          posts[index][step] = note
          notes.append(note)
        }
      }
      for (index, author) in authors.enumerated() {
        let others = notes.filter { $0.pubkey != author.publicKey }
        for (step, drawn) in rolls[index].enumerated() where posts[index][step] == nil {
          let target = others[Int(random.int64(in: 0...Int64(others.count - 1)))]
          posts[index][step] =
            drawn.roll < 10
            ? author.sign(
              createdAt: drawn.createdAt, kind: 6, tags: [["e", target.id.hex], ["p", target.pubkey.hex]],
              content: "")
            : author.sign(
              createdAt: drawn.createdAt, kind: 1, tags: [["q", target.id.hex]],
              content: text(lines: Int(random.int64(in: 1...4)), label: "\(index)-\(step) quote", &random))
        }
      }
      return posts.map { $0.compactMap { $0 } }
    }

    private static func addLive(_ timeline: inout [Timed], posts: [[Event]], _ random: inout SeededRandom) {
      for number in 0..<Int(random.int64(in: 8...14)) {
        let index = Int(random.int64(in: 0...Int64(authors.count - 1)))
        let at = random.int64(in: 2_000...(duration - 5_000))
        let note = authors[index].sign(
          createdAt: World.epoch + at / 1000 + 1, kind: 1,
          content: text(lines: Int(random.int64(in: 1...4)), label: "live \(number)", &random))
        timeline.append(Timed(at: at, action: .publish(note, relays: [relays[relayOfAuthor[index]]])))
      }
      var deleted: [(author: Int, note: Event)] = []
      for number in 0..<Int(random.int64(in: 3...5)) {
        let index = Int(random.int64(in: 0...Int64(authors.count - 1)))
        // Never an author's first post: author 1's is the forged deletion's target and must stay.
        let target = posts[index][Int(random.int64(in: 1...6))]
        let at = random.int64(in: 3_000...(duration - 5_000))
        let deletion = authors[index].sign(
          createdAt: World.epoch + at / 1000 + 2, kind: 5, tags: [["e", target.id.hex]], content: "deleted \(number)")
        timeline.append(Timed(at: at, action: .publish(deletion, relays: [relays[relayOfAuthor[index]]])))
        deleted.append((index, target))
      }
      addLiveReposts(&timeline, deleted: deleted, &random)
      // A deletion by someone else than the post's author: it must change nothing.
      let foreign = posts[1][0]
      let at = random.int64(in: 3_000...(duration - 5_000))
      let forged = authors[4].sign(
        createdAt: World.epoch + at / 1000, kind: 5, tags: [["e", foreign.id.hex]], content: "")
      timeline.append(Timed(at: at, action: .publish(forged, relays: [relays[relayOfAuthor[4]]])))
      for (index, author) in authors.enumerated() {
        let at = random.int64(in: 1_000...(duration - 5_000))
        let profile = author.sign(
          createdAt: World.epoch + at / 1000, kind: 0, content: "{\"name\":\"home author \(index)\"}")
        timeline.append(Timed(at: at, action: .storeProfile(profile)))
      }
    }

    /// Live reposts: one of a stranger's note that is stored only seconds later (its card resolves on a shown row), and
    /// one of a note its author deletes (the card shows the deletion, before or after the repost arrives).
    private static func addLiveReposts(
      _ timeline: inout [Timed], deleted: [(author: Int, note: Event)], _ random: inout SeededRandom
    ) {
      let at = random.int64(in: 8_000...(duration - 15_000))
      let target = stranger.sign(
        createdAt: World.epoch + at / 1000 - 30, kind: 1,
        content: text(lines: Int(random.int64(in: 1...4)), label: "stranger", &random))
      let reposter = Int(random.int64(in: 0...Int64(authors.count - 1)))
      let repost = authors[reposter].sign(
        createdAt: World.epoch + at / 1000 + 1, kind: 6, tags: [["e", target.id.hex], ["p", target.pubkey.hex]],
        content: "")
      timeline.append(Timed(at: at, action: .publish(repost, relays: [relays[relayOfAuthor[reposter]]])))
      timeline.append(Timed(at: at + random.int64(in: 2_000...6_000), action: .storeTarget(target)))
      guard let first = deleted.first else { return }
      let other = (first.author + 1) % authors.count
      let atDeleted = random.int64(in: 3_000...(duration - 5_000))
      let ofDeleted = authors[other].sign(
        createdAt: World.epoch + atDeleted / 1000 + 1, kind: 6,
        tags: [["e", first.note.id.hex], ["p", first.note.pubkey.hex]], content: "")
      timeline.append(Timed(at: atDeleted, action: .publish(ofDeleted, relays: [relays[relayOfAuthor[other]]])))
    }

    /// One history note: mostly one to eight lines, some with media, a link or a content warning.
    private static func post(
      _ author: TestSigner, createdAt: Int64, roll: Int64, at position: (author: Int, step: Int),
      _ random: inout SeededRandom
    ) -> Event {
      let (index, step) = position
      var content = text(lines: Int(random.int64(in: 1...8)), label: "\(index)-\(step)", &random)
      var tags: [Tag] = []
      switch roll {
      case 10..<25:
        let url = "https://media.example.com/\(index)-\(step).jpg"
        content += "\n" + url
        let width = random.int64(in: 400...2_000)
        let height = random.int64(in: 400...2_000)
        tags.append(["imeta", "url \(url)", "dim \(width)x\(height)", "m image/jpeg"])
      case 25..<32:
        content += "\nhttps://media.example.com/\(index)-\(step).mp4"
      case 32..<40:
        content += " https://example.com/article/\(index)-\(step)"
      case 45..<50:
        tags.append(["content-warning", "spoiler"])
      default:
        break
      }
      return author.sign(createdAt: createdAt, kind: 1, tags: tags, content: content)
    }

    static func text(lines: Int, label: String, _ random: inout SeededRandom) -> String {
      (0..<lines).map { line in
        let words = Int(random.int64(in: 2...14))
        return "\(label) line \(line) "
          + (0..<words).map { _ in "word" + String(random.int64(in: 0...999)) }
          .joined(separator: " ")
      }.joined(separator: "\n")
    }

    /// A canonical description of everything the plan drew (the fingerprint test hashes it).
    public var description: String {
      var text = "seed \(seed)\n"
      for relay in Self.relays {
        text += "\(relay.string) " + (history[relay] ?? []).map(\.id.hex).joined(separator: ",") + "\n"
      }
      text += "preloaded " + preloaded.map(\.id.hex).joined(separator: ",") + "\n"
      for timed in timeline {
        switch timed.action {
        case .publish(let event, let relays): text += "\(timed.at) publish \(event.id.hex) \(relays.map(\.string))\n"
        case .storeProfile(let event): text += "\(timed.at) profile \(event.id.hex)\n"
        case .storeTarget(let event): text += "\(timed.at) target \(event.id.hex)\n"
        case .reachable(let relay): text += "\(timed.at) reachable \(relay.string)\n"
        case .outage(let relay): text += "\(timed.at) outage \(relay.string)\n"
        }
      }
      return text
    }
  }

  /// The world loop running a `HomeWorldPlan`: fake relays, sessions, the home sync machine and a recording in-memory
  /// store, in virtual time. `advance(to:)` carries out the plan's actions and runs the world to an instant, and
  /// returns what the store inserted meanwhile (the timeline's feed).
  public struct HomeWorld {
    public let plan: HomeWorldPlan
    public internal(set) var world: World
    private var next = 0
    private var consumed = 0

    public static var config: SyncConfig {
      var config = SyncConfig()
      config.pageLimit = 40
      // A gap row's load fetches two pages per relay (one per kind class): a gap larger than that stays below what it
      // loaded (UX-3).
      config.gapPages = 2
      config.initialWindow = 3 * 3_600
      return config
    }

    public init(plan: HomeWorldPlan) {
      self.plan = plan
      let readOnly = AuthContext(isOwnRelay: false, hasSigner: false)
      let setups = HomeWorldPlan.relays.map { relay in
        var setup = WorldRelaySetup(
          config: FakeRelayConfig(url: relay), events: plan.history[relay] ?? [], policy: .lazy, auth: readOnly)
        setup.unreachable = relay == HomeWorldPlan.relays[2]
        return setup
      }
      var store = RecordingStore()
      store.preload(plan.preloaded)
      world = World(seed: plan.seed, relays: setups, signer: nil, store: store)
      consumed = 0
    }

    /// The authors the home timeline follows.
    public static var follows: [PublicKey] { HomeWorldPlan.authors.map(\.publicKey) }

    /// The store, as the timeline reads its first page from it.
    public var store: any SyncStore { world.store }

    /// Starts the home sync (call after reading the first page).
    public mutating func start() {
      world.broadcast(.foreground)
      var routes: [PublicKey: AuthorRoute] = [:]
      for (index, author) in HomeWorldPlan.authors.enumerated() {
        let relay = HomeWorldPlan.relays[HomeWorldPlan.relayOfAuthor[index]]
        routes[author.publicKey] = AuthorRoute(author: author.publicKey, relays: [relay], source: .relayList)
      }
      let setup = SyncSetup(
        account: World.account, follows: Self.follows, routes: routes,
        coverage: CoverageSnapshot(kinds: Self.config.kinds))
      world.startSync(setup, config: Self.config)
    }

    /// Carries out the actions due by `milliseconds` and runs the world there; returns the events the store inserted
    /// since the last call, in write order.
    public mutating func advance(to milliseconds: Int64) -> [Event] {
      while next < plan.timeline.count, plan.timeline[next].at <= milliseconds {
        let timed = plan.timeline[next]
        next += 1
        world.run(until: Instant(milliseconds: timed.at))
        switch timed.action {
        case .publish(let event, let relays): for relay in relays { world.relayPublishes(event, on: relay) }
        case .storeProfile(let event), .storeTarget(let event): world.storeLookedUp([event])
        case .reachable(let relay): world.setUnreachable(false, relay: relay)
        case .outage(let relay): outage(relay)
        }
      }
      world.run(until: Instant(milliseconds: milliseconds))
      guard let recording = world.store as? RecordingStore else { return [] }
      let fresh = Array(recording.inserted.dropFirst(consumed))
      consumed = recording.inserted.count
      return fresh
    }

    /// The author's relay publishes `event` now (a workload exercise: a deletion of a post on screen).
    public mutating func publish(_ event: Event) {
      guard let index = HomeWorldPlan.authors.firstIndex(where: { $0.publicKey == event.pubkey }) else { return }
      world.relayPublishes(event, on: HomeWorldPlan.relays[HomeWorldPlan.relayOfAuthor[index]])
    }

    /// `event` reaches the store now, verified, as a page from a slow relay would bring an older post (a relay's live
    /// stream only carries events newer than its subscription).
    public mutating func storeLate(_ event: Event) {
      world.storeLookedUp([event])
    }

    /// The throwaway signer of a home author.
    public static func signer(of author: PublicKey) -> TestSigner? {
      HomeWorldPlan.authors.first { $0.publicKey == author }
    }

    /// Problems the world loop recorded (an unverifiable event, a failed write, the step cap).
    public var violations: [String] { world.records.violations }
  }
#endif
