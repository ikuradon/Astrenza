import AstrenzaCore
import NostrKit
import RelayCore
import StoreCore

/// Sends what the account wrote until a relay took it (decision 0002, "Outbox"), pure: `(state, input, now) ->
/// (state, [command])`. The sync shell stores the entries, opens the sessions and feeds back what the pool reports.
///
/// - Every relay of an entry is tried on its own. One that took the event, or answered that it has it (`duplicate:`),
///   is done. One that refuses for good is not asked again. Any other end (`rate-limited:`, `error:`, no known reason,
///   no answer in `answerLimit`, no connection) is an attempt: the next one waits, from `firstWait` doubling up to
///   `longestWait`.
/// - A relay not done `lifetime` after the entry was written is given up. An entry a relay took leaves the outbox once
///   none of its relays waits; one no relay took fails, and stays until the user tries again or discards it.
/// - Offline or in the background nothing is sent, and what was on its way is taken back without counting an attempt.
///   Back online, entries no relay took are tried at once. A send without a socket waits for one and costs no attempt
///   either.
/// - While the relay asks the user something (AUTH), a send there waits for the answer up to `questionLimit`.
///
/// Waits are kept as wall times, which survive a relaunch; the limits of a running send are monotonic.
public struct OutboxMachine: Hashable, Sendable {
  /// How long an entry is tried for, in seconds.
  public static let lifetime: Int64 = 3 * 24 * 3600
  /// The wait after the first attempt and the longest one, in seconds.
  public static let firstWait: Int64 = 30
  public static let longestWait: Int64 = 2 * 3600
  public static let answerLimit: Interval = .seconds(30)
  public static let questionLimit: Interval = .minutes(2)
  /// A send without a socket is tried again when a session closed, or after this at the latest.
  public static let socketWait: Interval = .seconds(30)
  /// Relays without a session the outbox opens one to at once, so that queries keep sockets.
  public static let newSessions = 2
  /// The most of a relay's reason that is kept, in Unicode scalars: one character can be megabytes of marks.
  public static let reasonLimit = 200

  public enum Input: Hashable, Sendable {
    /// The stored entries of an earlier run.
    case restored([OutboxEntry])
    case added(OutboxEntry)
    /// Every relay of the entry (the answer to `plan`): those it has keep their state.
    case planned(EventID, [RelayURL])
    case answered(RelayURL, EventID, accepted: Bool, reason: RelayReason)
    /// A `send` found no socket.
    case noSocket(RelayURL, EventID)
    /// How a relay a send runs on stands: once when the send went to its session, then with every change.
    case status(RelayURL, RelayStatus.Link, asksUser: Bool)
    /// The shell closed the relay's session, whoever used it.
    case sessionClosed(RelayURL)
    /// The app is in the foreground with a network path.
    case online(Bool)
    /// Try again: a failed entry starts over.
    case retry(EventID)
    /// Entries the store no longer has (discarded, or deleted by a newer event): nothing of them is sent any more.
    case dropped([EventID])
    case timer
  }

  public enum Command: Hashable, Sendable {
    /// Send the entry's event on the relay's session, or open one. Without a socket: `noSocket`.
    case send(EventID, RelayURL)
    /// The pool must not send the event there any more, nor again after a reconnect.
    case withdraw(EventID, RelayURL)
    /// Find the relays of the people the entry is for: `planned`.
    case plan(EventID)
    /// Store the entry's new state.
    case save(OutboxEntry)
    /// The entry is done.
    case remove(EventID)
    case scheduleTimer(at: Instant)
    case cancelTimer
  }

  private struct Send: Hashable, Sendable {
    let id: EventID
    let relay: RelayURL
  }

  private struct Standing: Hashable, Sendable {
    var link: RelayStatus.Link
    var asksUser: Bool
  }

  public private(set) var entries: [EventID: OutboxEntry] = [:]
  public private(set) var online = true
  /// The sends running, with their time limit.
  private var sends: [Send: Instant] = [:]
  /// How the relays with a running send stand.
  private var standings: [RelayURL: Standing] = [:]
  /// Relays that had no socket, with the time they are tried again at the latest.
  private var socketWaits: [RelayURL: Instant] = [:]
  /// Entries whose relays are being looked up.
  private var planning: Set<EventID> = []
  private var timer: Instant?
  /// Entries changed by the input being handled.
  private var changed: Set<EventID> = []

  public init() {}

  /// The relays a send runs on: their sessions are in use.
  public var busyRelays: Set<RelayURL> { Set(sends.keys.map(\.relay)) }

  public func isSending(_ id: EventID, to relay: RelayURL) -> Bool { sends[Send(id: id, relay: relay)] != nil }

  /// The relays that may hold the event: those that took it, those that got it without an answer, and those a send runs
  /// on now, which may be a moment ahead of what was reported. Without any, nobody but this device has seen it.
  public func holders(of id: EventID) -> [RelayURL] {
    (entries[id]?.relays ?? []).filter { $0.mayHold || isSending(id, to: $0.relay) }.map(\.relay)
  }

  public var waitsForSocket: Bool { !socketWaits.isEmpty }

  public func asksUser(_ relay: RelayURL) -> Bool { standings[relay]?.asksUser ?? false }

  public mutating func handle(_ input: Input, now: Instant, unixTime: Int64) -> [Command] {
    var commands: [Command] = []
    changed = []
    switch input {
    case .answered, .noSocket, .status, .sessionClosed: heard(input, now: now, unixTime: unixTime, &commands)
    default: asked(input, unixTime: unixTime, &commands)
    }
    endLateSends(now: now, unixTime: unixTime, &commands)
    giveUp(unixTime: unixTime, &commands)
    let next = nextSends(now: now, unixTime: unixTime)
    settle(&commands)
    commands += next
    standings = standings.filter { busyRelays.contains($0.key) }
    schedule(now: now, unixTime: unixTime, &commands)
    return commands
  }

  // MARK: - State

  private func running(on relay: RelayURL) -> [Send] {
    sends.keys.filter { $0.relay == relay }.sorted(by: Self.before)
  }

  private static func before(_ lhs: Send, _ rhs: Send) -> Bool { (lhs.relay, lhs.id) < (rhs.relay, rhs.id) }

  private mutating func update(_ send: Send, _ body: (inout OutboxRelay) -> Void) {
    guard var entry = entries[send.id], let index = entry.relays.firstIndex(where: { $0.relay == send.relay })
    else { return }
    body(&entry.relays[index])
    change(entry)
  }

  private mutating func change(_ entry: OutboxEntry) {
    guard entries[entry.id] != entry else { return }
    entries[entry.id] = entry
    changed.insert(entry.id)
  }
}

// MARK: - Inputs
extension OutboxMachine {
  /// What the app, the store and the clock say.
  private mutating func asked(_ input: Input, unixTime: Int64, _ commands: inout [Command]) {
    switch input {
    case .restored(let stored): entries.merge(stored.map { ($0.id, $0) }) { known, _ in known }
    case .added(let entry): entries.merge([(entry.id, entry)]) { known, _ in known }
    case .planned(let id, let relays): planned(id, relays)
    case .online(let value): went(online: value, &commands)
    case .retry(let id): retry(id, unixTime: unixTime)
    case .dropped(let ids): for id in ids { drop(id, &commands) }
    default: timer = nil
    }
  }

  /// What the relays and their sessions say.
  private mutating func heard(_ input: Input, now: Instant, unixTime: Int64, _ commands: inout [Command]) {
    switch input {
    case .answered(let relay, let id, let accepted, let reason):
      answered(Send(id: id, relay: relay), accepted: accepted, reason: reason, unixTime: unixTime)
    case .noSocket(let relay, let id):
      if sends.removeValue(forKey: Send(id: id, relay: relay)) != nil { socketWaits[relay] = now + Self.socketWait }
    case .status(let relay, let link, let asksUser):
      stands(relay, Standing(link: link, asksUser: asksUser), now: now, unixTime: unixTime, &commands)
    case .sessionClosed(let relay):
      for send in running(on: relay) { cutOff(send) }
      socketWaits = [:]
    default: break
    }
  }

  private mutating func drop(_ id: EventID, _ commands: inout [Command]) {
    for send in sends.keys.filter({ $0.id == id }).sorted(by: Self.before) {
      sends[send] = nil
      commands.append(.withdraw(id, send.relay))
    }
    entries[id] = nil
    planning.remove(id)
  }

  private mutating func planned(_ id: EventID, _ relays: [RelayURL]) {
    planning.remove(id)
    guard var entry = entries[id] else { return }
    let known = Dictionary(entry.relays.map { ($0.relay, $0) }) { first, _ in first }
    let left = entry.relays.filter { !relays.contains($0.relay) && ($0.mayHold || isSending(id, to: $0.relay)) }
    entry.relays = relays.map { known[$0] ?? OutboxRelay(relay: $0) } + left
    entry.isPlanned = true
    change(entry)
  }

  private mutating func answered(_ send: Send, accepted: Bool, reason: RelayReason, unixTime: Int64) {
    let wasRunning = sends.removeValue(forKey: send) != nil
    if accepted || reason.prefix == .duplicate {
      update(send) {
        $0.progress = .taken
        $0.mayHold = true
        $0.reason = nil
      }
    } else if Self.isForGood(reason) {
      update(send) {
        guard $0.progress == .waiting else { return }
        $0.progress = .refused
        $0.mayHold = false
        $0.reason = Self.shortened(reason)
      }
    } else if wasRunning {
      failed(send, reason: Self.shortened(reason), unixTime: unixTime)
    }
  }

  /// Refusals another try does not change. `auth-required` is one: it comes only once authentication is not possible
  /// there or the user said no. A reason without a known prefix may be anything, so it is tried again.
  private static func isForGood(_ reason: RelayReason) -> Bool {
    switch reason.prefix {
    case .blocked, .invalid, .restricted, .pow, .mute, .unsupported, .authRequired: true
    default: false
    }
  }

  private static func shortened(_ reason: RelayReason) -> String {
    String(String.UnicodeScalarView(reason.raw.unicodeScalars.prefix(reasonLimit)))
  }

  /// A connected relay may hold what runs there from now on. A connection that failed or broke ends the sends there as
  /// attempts at once, so a dead relay does not keep a socket for the whole time limit. The first status of a send
  /// changes nothing else: a relay already waiting to reconnect may do so in time.
  private mutating func stands(
    _ relay: RelayURL, _ standing: Standing, now: Instant, unixTime: Int64, _ commands: inout [Command]
  ) {
    let before = standings[relay]
    let here = running(on: relay)
    guard !here.isEmpty else { return }
    standings[relay] = standing
    if standing.link == .open {
      for send in here { update(send) { $0.mayHold = true } }
    }
    if standing.asksUser != (before?.asksUser ?? false) {
      for send in here { sends[send] = now + (standing.asksUser ? Self.questionLimit : Self.answerLimit) }
    }
    if let before, before.link != standing.link, [.waiting, .closedForGood].contains(standing.link) {
      for send in here { endUnanswered(send, unixTime: unixTime, &commands) }
    }
  }

  /// The send ends without an attempt. It may have gone out a moment before anybody said that the relay was connected,
  /// so the relay may hold it: a deletion then goes there.
  private mutating func cutOff(_ send: Send) {
    sends[send] = nil
    update(send) { $0.mayHold = true }
  }

  private mutating func went(online value: Bool, _ commands: inout [Command]) {
    guard value != online else { return }
    online = value
    if value {
      socketWaits = [:]
      for var entry in entries.values where entry.status == .waiting {
        for index in entry.relays.indices { entry.relays[index].notBefore = 0 }
        change(entry)
      }
    } else {
      for send in sends.keys.sorted(by: Self.before) {
        commands.append(.withdraw(send.id, send.relay))
        cutOff(send)
      }
      planning = []
    }
  }

  /// Planned again as well: the lists may have changed since, the account's own first of all.
  private mutating func retry(_ id: EventID, unixTime: Int64) {
    guard var entry = entries[id], entry.status == .failed else { return }
    entry.createdAt = unixTime
    entry.isPlanned = false
    entry.relays = entry.relays.map { OutboxRelay(relay: $0.relay, mayHold: $0.mayHold, reason: $0.reason) }
    change(entry)
  }
}

// MARK: - Time
extension OutboxMachine {
  private mutating func endLateSends(now: Instant, unixTime: Int64, _ commands: inout [Command]) {
    for send in sends.keys.sorted(by: Self.before) where sends[send].map({ $0 <= now }) == true {
      endUnanswered(send, unixTime: unixTime, &commands)
    }
  }

  private mutating func endUnanswered(_ send: Send, unixTime: Int64, _ commands: inout [Command]) {
    sends[send] = nil
    commands.append(.withdraw(send.id, send.relay))
    failed(send, reason: nil, unixTime: unixTime)
  }

  /// An attempt that did not bring the event there. `reason`: the relay's words; without any, its last ones stay.
  private mutating func failed(_ send: Send, reason: String?, unixTime: Int64) {
    update(send) {
      guard $0.progress == .waiting else { return }
      $0.attempts += 1
      $0.notBefore = unixTime + Self.wait(after: $0.attempts)
      if let reason { $0.reason = reason }
    }
  }

  static func wait(after attempts: Int) -> Int64 {
    min(longestWait, firstWait << Int64(min(max(attempts, 1) - 1, 16)))
  }

  /// Entries whose time is over: the relays still waiting are given up, and an entry that never got its people's relays
  /// fails with those it has.
  private mutating func giveUp(unixTime: Int64, _ commands: inout [Command]) {
    for var entry in entries.values where entry.status != .failed && unixTime - entry.createdAt >= Self.lifetime {
      for index in entry.relays.indices where entry.relays[index].progress == .waiting {
        entry.relays[index].progress = .givenUp
        let send = Send(id: entry.id, relay: entry.relays[index].relay)
        if sends.removeValue(forKey: send) != nil { commands.append(.withdraw(send.id, send.relay)) }
      }
      entry.isPlanned = true
      planning.remove(entry.id)
      change(entry)
    }
  }
}

// MARK: - What goes out
extension OutboxMachine {
  /// The sends due now, oldest entry first and each entry's relays in their order.
  private mutating func nextSends(now: Instant, unixTime: Int64) -> [Command] {
    guard online else { return [] }
    socketWaits = socketWaits.filter { $0.value > now }
    var commands: [Command] = []
    for entry in entries.values.sorted(by: { ($0.createdAt, $0.id) < ($1.createdAt, $1.id) }) {
      if !entry.isPlanned, planning.insert(entry.id).inserted { commands.append(.plan(entry.id)) }
      for relay in entry.relays where relay.progress == .waiting && Self.isDue(relay, unixTime: unixTime) {
        let send = Send(id: entry.id, relay: relay.relay)
        guard sends[send] == nil, socketWaits[relay.relay] == nil else { continue }
        sends[send] = now + (asksUser(relay.relay) ? Self.questionLimit : Self.answerLimit)
        if standings[relay.relay]?.link == .open { update(send) { $0.mayHold = true } }
        commands.append(.send(entry.id, relay.relay))
      }
    }
    return commands
  }

  /// A wait longer than any this machine sets means that the clock was set back: it is over.
  private static func isDue(_ relay: OutboxRelay, unixTime: Int64) -> Bool {
    relay.notBefore <= unixTime || relay.notBefore > unixTime + longestWait
  }

  /// Stores what changed, and lets go of the entries that are done.
  private mutating func settle(_ commands: inout [Command]) {
    for id in changed.sorted() {
      if let entry = entries[id] { commands.append(.save(entry)) }
    }
    for entry in entries.values.sorted(by: { $0.id < $1.id })
    where entry.status == .sent && entry.isPlanned && !entry.relays.contains(where: { $0.progress == .waiting }) {
      entries[entry.id] = nil
      commands.append(.remove(entry.id))
    }
  }

  private mutating func schedule(now: Instant, unixTime: Int64, _ commands: inout [Command]) {
    func instant(_ unix: Int64) -> Instant { now + .seconds(max(0, unix - unixTime)) }
    var times = Array(sends.values)
    for entry in entries.values where entry.status != .failed {
      times.append(instant(entry.createdAt + Self.lifetime))
      guard online else { continue }
      times += entry.relays.filter { $0.progress == .waiting && !isSending(entry.id, to: $0.relay) }
        .map { socketWaits[$0.relay] ?? instant($0.notBefore) }
    }
    let next = times.min()
    guard next != timer else { return }
    timer = next
    commands.append(next.map { .scheduleTimer(at: $0) } ?? .cancelTimer)
  }
}
