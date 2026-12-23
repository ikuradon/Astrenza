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
  }

  private static func outboxEntry(_ event: VerifiedEvent, at time: Int64) -> OutboxEntry {
    OutboxEntry(
      event: event.event, createdAt: time, relays: [OutboxRelay(relay: relayA), OutboxRelay(relay: relayB)],
      isPlanned: true)
  }
}
