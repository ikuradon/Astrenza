import NostrKit
import NostrTestSupport
import RelayCore
import StoreCore

// The outbox every store must show (`OutboxStore`, decision 0002, "Outbox").
extension StoreConformance {
  /// Two entries through their life: stored with their events, saved, done, and taken back.
  public static func runOutbox<Store: OutboxStore & EventStore>(on store: inout Store) throws {
    let post = try note(100, "from the outbox")
    let deletion = try verified(
      author.sign(createdAt: 200, kind: 5, tags: [["e", post.id.hex]], content: ""))
    var entry = outboxEntry(post, at: 1000)
    try check(try store.insert(post, outbox: entry, dropping: []).inserted == [post.id], "stored with its entry")
    try check(try store.event(id: post.id) == post.event, "the timelines read it like any event")
    try check(try store.relays(seen: post.id).isEmpty, "no relay sent it")
    entry.relays[0].progress = .refused
    entry.relays[0].reason = "blocked: no"
    entry.relays[1].attempts = 2
    entry.relays[1].notBefore = 1060
    entry.relays[1].mayHold = true
    entry.relays[1].tookOnce = true
    entry.isPlanned = false
    entry.createdAt = 1001
    try store.saveOutbox(entry)
    try check(try store.outbox(account: author.publicKey) == [entry], "everything of an entry is saved")
    try check(try store.outbox(account: other.publicKey).isEmpty, "per account")

    // A deletion request takes the place of what it deletes, in one write.
    let second = outboxEntry(deletion, at: 1002)
    _ = try store.insert(deletion, outbox: second, dropping: [post.id])
    try check(try store.outbox(account: author.publicKey) == [second], "the deleted event is not sent any more")
    try check(try store.event(id: post.id) != nil, "its event stays")
    try store.saveOutbox(entry)
    try check(try store.outbox(account: author.publicKey) == [second], "a late save brings nothing back")
    let all = TimelineRange()
    func shown() throws -> Int {
      try store.timelineCount(
        matching: Filter(authors: [author.publicKey], kinds: [1]), between: all, newerThan: nil, unreadRange: nil,
        cap: 10)
    }
    try check(try shown() == 0, "the post counts as deleted")

    // Taking an event back leaves nothing of it; one without an entry stays.
    try store.discardOutbox([deletion.id, post.id])
    try check(try store.event(id: deletion.id) == nil, "the event is gone with its entry")
    try check(try store.event(id: post.id) != nil, "an event without an entry is not the outbox's")
    try check(try shown() == 1, "a deletion taken back deletes nothing")
    try store.removeOutbox(deletion.id)
    try check(try store.outbox(account: author.publicKey).isEmpty, "nothing left")

    // Stored in one second, the higher id first.
    let twins = try [note(101, "one"), note(102, "two")].sorted { $0.id > $1.id }
    for twin in twins { _ = try store.insert(twin, outbox: outboxEntry(twin, at: 1010), dropping: []) }
    try check(try store.outbox(account: author.publicKey).map(\.id) == twins.map(\.id), "in the order they came")
    for twin in twins { try store.removeOutbox(twin.id) }
    try runDeliveries(on: &store)
  }

  /// A post of somebody else's that is sent on, and what came of it.
  private static func runDeliveries<Store: OutboxStore & EventStore>(on store: inout Store) throws {
    let theirs = try verified(other.sign(createdAt: 300, kind: 1, content: "sent on"))
    let broadcast = OutboxEntry(
      event: theirs.event, createdAt: 1003, relays: [OutboxRelay(relay: relayA)], isPlanned: true,
      account: author.publicKey, isBroadcast: true)
    _ = try store.insert(theirs, outbox: broadcast, dropping: [])
    try check(try store.outbox(account: author.publicKey) == [broadcast], "whose outbox it is in, and why")
    let refused = OutboxRelay(relay: relayA, progress: .refused, reason: "blocked: no")
    try store.keep(Delivery(id: theirs.id, relays: [refused], endedAt: 1004), account: author.publicKey)
    try check(try store.outbox(account: author.publicKey).isEmpty, "done")
    let taken = Delivery(
      id: theirs.id, relays: [OutboxRelay(relay: relayA, progress: .taken, mayHold: true)], endedAt: 1005)
    try store.keep(taken, account: author.publicKey)
    try check(try store.deliveries(account: author.publicKey) == [taken], "what came of it last")
    try check(try store.deliveries(account: other.publicKey).isEmpty, "per account")
    for number in 0..<Delivery.limit {
      let id = try verified(author.sign(createdAt: Int64(number), kind: 1, content: "\(number)")).id
      try store.keep(Delivery(id: id, relays: [], endedAt: 2000 + Int64(number)), account: author.publicKey)
    }
    let kept = try store.deliveries(account: author.publicKey)
    try check(kept.count == Delivery.limit && !kept.contains(taken), "the oldest goes")
    try check(kept.first?.endedAt == 1999 + Int64(Delivery.limit), "the newest first")
  }

  private static func outboxEntry(_ event: VerifiedEvent, at time: Int64) -> OutboxEntry {
    OutboxEntry(
      event: event.event, createdAt: time, relays: [OutboxRelay(relay: relayA), OutboxRelay(relay: relayB)],
      isPlanned: true)
  }
}
