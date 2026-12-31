import AstrenzaCore
import NostrKit
import RelayCore
import StoreCore

// The line of each relay: what goes out next. One event at a time, so that nothing is lost of the order when one of them
// has to wait, and nothing of its time runs out behind the others.
extension OutboxMachine {
  /// After this long without a word but the limit, in seconds, the waits grow like those of any other failure.
  static let limitPatience: Int64 = 600
  static let firstLimitWait: Int64 = 10
  static let steadyLimitWait: Int64 = 120
  /// What is shown of a relay that takes no connection for the moment: the same as of one that takes no event.
  static let refusedWords = "rate-limited:"

  /// Where an entry stands: by the date its author gave it, then in the order they were stored.
  struct Place: Hashable, Sendable {
    let date: Int64
    let number: Int
    /// The posts it answers: where one of them still waits, it waits too.
    let answers: Set<EventID>

    init(_ entry: OutboxEntry, number: Int) {
      // The date of a wrapped message is made up.
      date = entry.event.kind == MessageRoutes.wrapKind ? entry.createdAt : entry.event.createdAt
      self.number = number
      let thread = entry.event.replyReferences
      answers = Set([thread?.root?.id, thread?.parent.id].compactMap(\.self)).subtracting([entry.id])
    }
  }

  /// A relay that takes no more events for the moment, whichever they are. Only the first of its line is tried: relays
  /// count what they refuse too.
  struct Limit: Hashable, Sendable {
    /// Unix seconds.
    let since: Int64
    var wait: Int64
    var until: Int64
    var words: String

    var isLong: Bool { until - since > OutboxMachine.limitPatience }
  }

  /// How long the last limit of a relay lasted, in seconds, and when it ended.
  struct Pace: Hashable, Sendable {
    let lasted: Int64
    let openedAt: Int64
  }

  /// The waits double from `firstLimitWait` to `steadyLimitWait`, and on from there once the relay said nothing else for
  /// `limitPatience`. A relay that took a few and stops again takes the next few after about as long as before: asked
  /// from the start each time, one that allows two posts in three minutes would refuse more than it takes.
  mutating func limited(_ send: Send, _ reason: RelayReason, unixTime: Int64) {
    let words = Self.shortened(reason)
    update(send) { if $0.progress == .waiting { $0.reason = words } }
    let given = reason.retryAfterMilliseconds.map { Int64($0) / 1000 } ?? 0
    let since = limits[send.relay]?.since ?? unixTime
    let most = unixTime - since < Self.limitPatience ? Self.steadyLimitWait : Self.longestWait
    let wait =
      if let last = limits[send.relay]?.wait {
        max(last, min(last * 2, most))
      } else if let pace = paces[send.relay], unixTime - pace.openedAt < Self.limitPatience {
        min(max(pace.lasted, Self.firstLimitWait), Self.limitPatience)
      } else {
        Self.firstLimitWait
      }
    let until = unixTime + max(wait, min(given, Self.longestWait))
    limits[send.relay] = Limit(since: since, wait: wait, until: until, words: words)
  }

  /// What was on its way to a connected relay may be there, so that was an attempt. Else nothing went out.
  mutating func heldBack(
    _ relay: RelayURL, _ hold: ConnectionHold, unixTime: Int64, _ commands: inout [Command]
  ) {
    guard let send = running(on: relay) else { return }
    holds[relay] = hold
    if standings[relay]?.link == .open { return endUnanswered(send, unixTime: unixTime, &commands) }
    sends[send] = nil
    commands.append(.withdraw(send.id, send.relay))
  }

  mutating func opens(_ relay: RelayURL, unixTime: Int64) {
    guard let limit = limits.removeValue(forKey: relay) else { return }
    paces[relay] = Pace(lasted: unixTime - limit.since, openedAt: unixTime)
  }

  /// The post `entry` waits for on this relay: one it answers that is neither there nor given up. One whose people's
  /// relays are still asked for may get this relay too.
  private func awaited(by entry: OutboxEntry, on relay: RelayURL) -> OutboxEntry? {
    places[entry.id]?.answers.lazy.compactMap { entries[$0] }.first { post in
      post.relays.first { $0.relay == relay }.map { $0.progress == .waiting } ?? !post.isPlanned
    }
  }

  /// Nobody can be asked for it in this run, nor for the post it waits for.
  func needsUser(_ entry: OutboxEntry, on relay: RelayURL) -> Bool {
    unanswerable.contains(Send(id: entry.id, relay: relay))
      || awaited(by: entry, on: relay).map { needsUser($0, on: relay) } ?? false
  }

  /// What would go to the relay now if it took everything at once.
  func due(on relay: RelayURL, unixTime: Int64) -> [EventID] {
    entries.values.filter { entry in
      entry.relays.contains { $0.relay == relay && $0.progress == .waiting && Self.isOver($0.notBefore, unixTime) }
        && !needsUser(entry, on: relay)
    }.map(\.id).sorted()
  }

  /// The sends due now: the first of each free relay's line, each entry's relays in their order.
  mutating func nextSends(now: Instant, unixTime: Int64) -> [Command] {
    guard online else { return [] }
    socketWaits = socketWaits.filter { $0.value > now }
    holds = holds.filter { $0.value.until > now }
    var commands: [Command] = []
    for entry in entries.values.sorted(by: comesBefore) {
      if !entry.isPlanned, planning.insert(entry.id).inserted { commands.append(.plan(entry.id)) }
      for relay in entry.relays where nextTry(of: entry, on: relay, now: now, unixTime: unixTime) == now {
        let send = Send(id: entry.id, relay: relay.relay)
        sends[send] = now + (asksUser(relay.relay) ? Self.questionLimit : Self.answerLimit)
        if standings[relay.relay]?.link == .open { update(send) { $0.mayHold = true } }
        commands.append(.send(entry.id, relay.relay))
      }
    }
    return commands
  }

  private func comesBefore(_ lhs: OutboxEntry, _ rhs: OutboxEntry) -> Bool {
    guard let left = places[lhs.id], let right = places[rhs.id] else { return lhs.id < rhs.id }
    return (left.date, left.number) < (right.date, right.number)
  }

  /// When the event may go there: `now` when it may. Nil when no time says so: the relay is busy with another one, the
  /// post it answers has to go first, or it is not waiting at all.
  private func nextTry(of entry: OutboxEntry, on relay: OutboxRelay, now: Instant, unixTime: Int64) -> Instant? {
    guard relay.progress == .waiting, !busyRelays.contains(relay.relay), !needsUser(entry, on: relay.relay),
      awaited(by: entry, on: relay.relay) == nil
    else { return nil }
    if let hold = holds[relay.relay] { return hold.until }
    if let socket = socketWaits[relay.relay] { return socket }
    let waits = [relay.notBefore, limits[relay.relay]?.until ?? 0].filter { !Self.isOver($0, unixTime) }
    return waits.max().map { now + .seconds($0 - unixTime) } ?? now
  }

  /// A wait longer than any this machine sets means that the clock was set back: it is over.
  private static func isOver(_ wait: Int64, _ unixTime: Int64) -> Bool {
    wait <= unixTime || wait > unixTime + longestWait
  }

  mutating func schedule(now: Instant, unixTime: Int64, _ commands: inout [Command]) {
    var times = Array(sends.values)
    for entry in entries.values where entry.status != .failed {
      times.append(now + .seconds(max(0, entry.createdAt + Self.lifetime - unixTime)))
      guard online else { continue }
      times += entry.relays.compactMap { nextTry(of: entry, on: $0, now: now, unixTime: unixTime) }
    }
    let next = times.min()
    guard next != timer else { return }
    timer = next
    commands.append(next.map { .scheduleTimer(at: $0) } ?? .cancelTimer)
  }

  /// Stores what changed, and lets go of the entries that are done.
  mutating func settle(unixTime: Int64, _ commands: inout [Command]) {
    for id in changed.sorted() {
      if let entry = entries[id] { commands.append(.save(entry)) }
    }
    for entry in entries.values.filter(\.isDone).sorted(by: { $0.id < $1.id }) {
      (entries[entry.id], places[entry.id]) = (nil, nil)
      commands.append(.finished(entry))
    }
    let waited = Set(entries.values.flatMap { $0.relays.filter { $0.progress == .waiting }.map(\.relay) })
    limits = limits.filter { waited.contains($0.key) || !Self.isOver($0.value.until, unixTime) }
  }

  // MARK: - What a screen shows

  /// The entries as they stand for somebody who looks: what waits behind a limit or another post stands as that does.
  public var shown: [EventID: OutboxEntry] { entries.mapValues(shown) }

  private func shown(_ entry: OutboxEntry) -> OutboxEntry {
    var entry = entry
    for index in entry.relays.indices where entry.relays[index].progress == .waiting {
      let relay = entry.relays[index].relay
      var isTriedForLong = false
      if let limit = limits[relay] {
        entry.relays[index].reason = limit.words
        isTriedForLong = limit.isLong
      } else if holds[relay]?.reason == .refused {
        entry.relays[index].reason = Self.refusedWords
      } else {
        if entry.relays[index].reason.map(UnsentReason.init) == .limited { entry.relays[index].reason = nil }
        isTriedForLong = isBehindATriedOne(entry, on: relay)
      }
      if isTriedForLong { entry.relays[index].attempts = max(1, entry.relays[index].attempts) }
    }
    return entry
  }

  private func isBehindATriedOne(_ entry: OutboxEntry, on relay: RelayURL) -> Bool {
    guard let post = awaited(by: entry, on: relay) else { return false }
    return post.relays.contains { $0.relay == relay && $0.attempts > 0 } || isBehindATriedOne(post, on: relay)
  }
}
