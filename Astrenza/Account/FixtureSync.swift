import TimelineSources

#if DEBUG
  import AccountKeys
  import Foundation
  import NostrCrypto
  import NostrKit
  import RelayCore
  import RelayPool
  import Store
  import StoreCore
  import Sync
  import SyncCore

  /// A sync that answers at once with the synthetic states of `FixtureData`, or whose discovery stays on the account's
  /// lists. A refresh takes five seconds, then stores the next synthetic posts (`FixtureTimeline.refreshed`) in one
  /// batch, or in two a second apart, newer first (`splitRefresh`), and marks their end as the sync does (an empty
  /// batch). With `lateRefresh` it takes that long, marks its end first with nothing stored, and stores its posts its
  /// `delay` later, as the live stream brings a post after a refresh found nothing.
  actor FixtureSync: AccountSync {
    let account: PublicKey
    let store: FixtureEventStore
    private let discovery: FixtureDiscovery
    private var discoveries = 0
    private let offline: Bool
    private let splitRefresh: Bool
    private let lateRefresh: FixtureTimeline.LateRefresh?
    private let launchMode: FixtureLaunch
    private let refuses: Bool
    private let asksWhoReads: Bool
    private let messages: FixtureMessages?
    private var newMessage: Task<Void, Never>?
    private let searches: Bool
    private let readsOwnRelays: Bool
    let storage: FixtureStorage?
    private var follows = FixtureData.follows
    private var swap: Task<Void, Never>?
    private var state = SyncState()
    private var subscribers: [AsyncStream<SyncState>.Continuation] = []
    private var storedSubscribers: [AsyncStream<[Event]>.Continuation] = []
    private var refreshes = 0
    /// Refresh marks sent: the number of the last one.
    private var marks = 0
    private var askedForReplies = false

    init(
      account: PublicKey, store: FixtureEventStore, discovery: FixtureDiscovery = .finds, offline: Bool = false,
      splitRefresh: Bool = false, lateRefresh: FixtureTimeline.LateRefresh? = nil, launch: FixtureLaunch = .discover,
      refuses: Bool = false, asksWhoReads: Bool = false, searches: Bool = true, messages: FixtureMessages? = nil,
      readsOwnRelays: Bool = false, storage: FixtureStorage? = nil
    ) {
      self.account = account
      self.store = store
      self.discovery = discovery
      self.offline = offline
      self.splitRefresh = splitRefresh
      self.lateRefresh = lateRefresh
      launchMode = launch
      self.refuses = refuses
      self.asksWhoReads = asksWhoReads
      self.messages = messages
      self.searches = searches
      self.readsOwnRelays = readsOwnRelays
      self.storage = storage
    }

    func launch() {
      switch launchMode {
      case .discover, .answering: return discover()
      case .noSnapshot:
        state.discovery.phase = .running(.account)
        Task { await self.somebodyAnswers() }
      case .snapshot, .swap, .slow:
        state.discovery.phase = .finished
        state.discovery.source = .snapshot
        state.discovery.account = FixtureData.summary(account)
        state.discovery.background = .account
      }
      publish()
    }

    func discover() {
      discoveries += 1
      (state.discovery, state.paused) = (DiscoveryState(), nil)
      switch (discovery, discoveries) {
      case (.stays, _): state.discovery.phase = .running(.account)
      case (.silent, 1): (state.discovery.phase, state.discovery.isUnanswered) = (.finished, true)
      case (.silent, 2):
        (state.discovery.phase, state.paused) = (.running(.account), .networkPathDown)
        Task {
          try? await Task.sleep(for: .seconds(4))
          self.discover()
        }
      case (.silent, _), (.finds, _):
        (state.discovery.phase, state.discovery.account) = (.finished, FixtureData.summary(account))
      }
      publish()
    }

    func startHome(discoversLater: Bool) async {
      if launchMode == .slow { try? await Task.sleep(for: .seconds(FixtureTimeline.slowSeconds)) }
      FixtureData.home(&state, now: Date(), readsOwnRelays: readsOwnRelays)
      state.homeFloor = FixtureTimeline.start
      state.meteredPath = false
      state.relays[FixtureData.relays[0]]?.searches = searches
      if offline { state.paused = .networkPathDown }
      if refuses { for post in FixtureTimeline.written { list(post, .refused) } }
      state.deliveries = FixtureTimeline.delivered(by: account, in: store)
      if asksWhoReads {
        state.authQuestions = FixtureData.relays.prefix(2).enumerated().map { number, relay in
          AuthQuestion(id: AuthQuestionID(value: UInt64(number)), relay: relay, account: account)
        }
      }
      publish()
      if messages != nil, newMessage == nil {
        newMessage = Task { await self.friendWrites("A synthetic message that just came.", after: .seconds(3)) }
      }
      if launchMode == .swap, swap == nil {
        swap = Task {
          try? await Task.sleep(for: .seconds(FixtureTimeline.swapSeconds))
          guard !Task.isCancelled else { return }
          self.swapIn()
        }
      }
    }

    /// The background discovery's result, with one more follow: the sync moves to it and the timeline is rebuilt.
    private func swapIn() {
      follows.append(FixtureTimeline.swapAuthor)
      state.discovery.source = .discovery
      state.discovery.background = nil
      state.discovery.changes += 1
      state.discovery.followsChanges += 1
      publish()
    }

    /// Four of the six relays asked, half a second after each other.
    private func somebodyAnswers() async {
      for count in 1...4 {
        try? await Task.sleep(for: .milliseconds(500))
        state.discovery.answers = FixtureWaits.discovery(count)
        publish()
      }
    }

    func pull() -> AsyncStream<RelayAnswers> {
      let (stream, answers) = AsyncStream.makeStream(of: RelayAnswers.self)
      Task {
        if launchMode == .answering {
          for count in 1...4 {
            answers.yield(FixtureWaits.answers(count))
            try? await Task.sleep(for: .milliseconds(500))
          }
        }
        await refresh()
        answers.yield(FixtureWaits.answers(6))
        answers.finish()
      }
      return stream
    }

    private func refresh() async {
      try? await Task.sleep(for: lateRefresh?.length ?? FixtureTimeline.refreshLength)
      refreshes += 1
      let posts = FixtureTimeline.refreshed(refreshes)
      if let lateRefresh {
        Task {
          try? await Task.sleep(for: lateRefresh.delay)
          self.stored(posts)
        }
        return
      }
      guard splitRefresh else { return stored(posts) }
      for (index, post) in posts.sorted(by: { $0.createdAt > $1.createdAt }).enumerated() {
        if index > 0 { try? await Task.sleep(for: .seconds(1)) }
        stored([post])
      }
    }

    /// An empty batch to every subscriber; returns its number.
    func markStored() -> Int {
      marks += 1
      for subscriber in storedSubscribers { subscriber.yield([]) }
      return marks
    }

    /// The fixture has no relays to fill a gap from: the fill ends at once, with nothing stored.
    func fillGap(_ range: ClosedRange<Int64>, end: GapEnd) async -> GapFillResult {
      GapFillResult(stops: [], gaps: state.gaps, mark: markStored(), asked: range)
    }

    /// Two days of posts lie below the stored ones, a second away; nothing older.
    func loadOlder(through: Int64, span: Int64, tapped: Bool, below: TimelineCursor?) async -> EndSliceResult {
      let slice = (through - span)...through
      guard !offline else { return EndSliceResult(slice: slice, outcome: .waiting(.offline)) }
      try? await Task.sleep(for: .seconds(1))
      let posts = FixtureTimeline.older(in: slice)
      stored(posts)
      return EndSliceResult(
        slice: slice, outcome: .answered(holes: false, cut: false), askedDownTo: slice.lowerBound, sent: true,
        posts: posts.count, mark: markStored())
    }

    func writeRelays() -> [RelayURL] { FixtureData.relays }

    /// The fixture's own store is all the relays there are.
    func newest(_ record: AccountRecord) -> NewestRecord {
      let stored = try? store.events(matching: Filter(authors: [account], kinds: [record.rawValue], limit: 1))
      return stored?.first.map(NewestRecord.newest) ?? .none
    }

    func answerAuth(_ id: AuthQuestionID, _ answer: AuthAnswer) {
      state.authQuestions.removeAll { $0.id == id }
      publish()
    }

    func stored(_ posts: [Event]) {
      store.add(posts)
      for subscriber in storedSubscribers { subscriber.yield(posts) }
    }

    func unseenFollows() -> [PublicKey]? { FixtureData.unseenFollows }

    func homeAuthors() -> [PublicKey]? { state.discovery.phase == .finished ? follows + [account] : nil }

    /// The store holds every fixture post already: what it lacks, no relay has.
    func lookUpNotes(_ ids: [EventID], hints: [EventID: NoteHints], tapped: Bool) -> NoteLookupResult {
      let found = Set(((try? store.events(matching: Filter(ids: ids))) ?? []).map(\.id))
      return NoteLookupResult(found: found, notFound: Set(ids).subtracting(found))
    }

    /// The store holds every fixture post already: a query asks nothing and ends complete at once. A search finds what
    /// only a relay holds. The first question for the replies to the fixture note is not answered.
    func query(_ spec: QuerySpec, readsLocal: Bool) -> AsyncStream<QueryUpdate> {
      if let slow = newerProfile(spec) { return slow }
      let (stream, continuation) = AsyncStream.makeStream(of: QueryUpdate.self)
      if let words = spec.search {
        let found = FixtureTimeline.onlyOnRelays.filter { $0.content.localizedCaseInsensitiveContains(words) }
        store.add(found)
        continuation.yield(.found(found))
        continuation.yield(.ended(.complete))
        return stream
      }
      let filter = Filter(
        authors: spec.authors.isEmpty ? nil : spec.authors, kinds: spec.kinds, tagValues: spec.tags)
      if readsLocal, let local = try? store.events(matching: filter) { continuation.yield(.local(local)) }
      let isSilent =
        !askedForReplies && spec.kinds.contains(1) && spec.tags["e"]?.contains(FixtureTimeline.reposted.id.hex) == true
      if isSilent { askedForReplies = true }
      let silent = QueryPartialReason.stopped(RelayURL("wss://silent.example.com"), .stalled(.unreachable))
      continuation.yield(.ended(isSilent ? .partial([silent]) : .complete))
      return stream
    }

    /// Every query is covered: the store holds all there is.
    func queryCoverage(_ spec: QuerySpec, leavingOut: Set<RelayURL>) -> [ClosedRange<Int64>] {
      [spec.since...(spec.until ?? .max)]
    }

    func storedEventsCountingMarks() -> StoredEvents {
      let (stream, continuation) = AsyncStream.makeStream(of: [Event].self)
      storedSubscribers.append(continuation)
      return StoredEvents(events: stream, marksBefore: marks)
    }

    func stop() {
      swap?.cancel()
      newMessage?.cancel()
      for subscriber in subscribers { subscriber.finish() }
      for subscriber in storedSubscribers { subscriber.finish() }
    }
    func setNetworkPath(_ status: NetworkPathStatus) {}
    func setMobileData(_ on: Bool, picturesWait: Bool) {
      guard on != state.mobileData || picturesWait != state.picturesWait else { return }
      (state.mobileData, state.picturesWait) = (on, picturesWait)
      publish()
    }

    func states() -> AsyncStream<SyncState> {
      let (stream, continuation) = AsyncStream.makeStream(of: SyncState.self, bufferingPolicy: .bufferingNewest(1))
      subscribers.append(continuation)
      continuation.yield(state)
      return stream
    }

    func follow(lifecycle source: some ApplicationLifecycleSource) -> Task<Void, Never> { Task {} }

    private func publish() {
      for subscriber in subscribers { subscriber.yield(state) }
    }
  }

  // What the account writes and sends on.
  extension FixtureSync {
    /// No relay: what the account writes is only stored. A post looks as if three relays answered (`send`).
    func publish(_ event: Event) {
      stored([event])
      if refuses {
        list(event, .refused)
      } else if event.kind == 1 {
        send(OutboxEntry(event: event, createdAt: event.createdAt, relays: [], isPlanned: true), to: FixtureData.relays)
      }
    }

    func broadcast(_ id: EventID, to relays: [RelayURL]) throws {
      guard let event = try? store.event(id: id) else { throw PublishError.notHere }
      let known = state.deliveries[id]?.relays ?? []
      send(
        OutboxEntry(event: event, createdAt: 0, relays: known, isPlanned: true, account: account, isBroadcast: true),
        to: relays)
    }

    /// The first fixture relay has every post, the second lacks what it did not take, and the third says nothing.
    func check(_ id: EventID, on relay: RelayURL) async -> PostCheck? {
      let place = FixtureData.relays.firstIndex(of: relay) ?? 1
      try? await Task.sleep(for: .seconds(place + 1))
      if state.deliveries[id]?.relays.contains(where: { $0.relay == relay && $0.progress == .taken }) == true {
        return .has
      }
      return place == 0 ? .has : place == 1 ? .lacks : .silent
    }

    /// One relay answers after the other, two seconds apart. All take it but the third, which refuses the account's posts
    /// until they are sent again.
    private func send(_ entry: OutboxEntry, to relays: [RelayURL]) {
      var entry = entry
      entry.add(relays, at: entry.createdAt)
      show(entry)
      Task { [entry] in
        var entry = entry
        for index in entry.relays.indices where entry.relays[index].progress == .waiting {
          try? await Task.sleep(for: .seconds(2))
          let isRefused = !entry.isBroadcast && index == 2
          entry.relays[index].progress = isRefused ? .refused : .taken
          entry.relays[index].reason = isRefused ? FixtureTimeline.refusal : nil
          self.show(entry)
        }
        self.state.outbox[entry.id] = nil
        self.state.deliveries[entry.id] = Delivery(id: entry.id, relays: entry.relays, endedAt: 0)
        self.publish()
      }
    }

    private func show(_ entry: OutboxEntry) {
      state.outbox[entry.id] = OutboxItem(entry)
      publish()
    }

    func retry(_ id: EventID) {
      if let event = try? store.event(id: id) { list(event, .waiting) }
    }

    /// As the sync's: the event leaves the store, and a deletion nobody stores tells the timelines.
    func discard(_ id: EventID) {
      state.outbox[id] = nil
      publish()
      store.remove(id)
      let deletion = EventDraft(
        kind: 5, content: "", tags: [["e", id.hex]], createdAt: Int64(Date.now.timeIntervalSince1970))
      guard let deletion = try? FixtureData.writerKey.sign(deletion) else { return }
      for subscriber in storedSubscribers { subscriber.yield([deletion]) }
    }

    private func list(_ event: Event, _ progress: OutboxRelay.Progress) {
      let relay = OutboxRelay(
        relay: FixtureData.relays[0], progress: progress, reason: FixtureTimeline.refusal)
      state.outbox[event.id] = OutboxItem(
        OutboxEntry(event: event, createdAt: event.createdAt, relays: [relay], isPlanned: true))
      publish()
    }
  }

  // Direct messages (`FixtureMessages`): a relay takes each wrap after a second, and the friend answers a while later.
  extension FixtureSync {
    func lookUpMessageRelays(of people: [PublicKey]) -> [PublicKey: [RelayURL]] {
      guard let messages else { return [:] }
      let relays = Array(FixtureData.relays.prefix(1))
      return Dictionary(uniqueKeysWithValues: people.map { ($0, messages.takesMessages($0) ? relays : []) })
    }

    func publish(wrap: Event) throws {
      guard let messages else { throw PublishError.stopped }
      guard let verified = VerifiedEvent(verifying: wrap) else { throw PublishError.notVerified }
      let entry = OutboxEntry(
        event: wrap, createdAt: wrap.createdAt, relays: [OutboxRelay(relay: FixtureData.relays[0])], isPlanned: true,
        account: account)
      _ = try messages.store.insert(verified, outbox: entry, dropping: [])
      state.outbox[wrap.id] = OutboxItem(entry)
      publish()
      for subscriber in storedSubscribers { subscriber.yield([wrap]) }
      Task { await take(wrap, messages) }
    }

    private func take(_ wrap: Event, _ messages: FixtureMessages) async {
      try? await Task.sleep(for: .seconds(1))
      try? messages.store.removeOutbox(wrap.id)
      state.outbox[wrap.id] = nil
      publish()
      guard MessageRoutes.receiver(of: wrap) == messages.friend.publicKey else { return }
      await friendWrites("A synthetic answer.", after: .seconds(8))
    }

    private func friendWrites(_ text: String, after pause: Duration) async {
      try? await Task.sleep(for: pause)
      guard !Task.isCancelled, let new = try? messages?.fromFriend(text) else { return }
      for subscriber in storedSubscribers { subscriber.yield(new) }
    }
  }
#endif
