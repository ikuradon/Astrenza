import AstrenzaCore
import Foundation
import GRDB
import NostrKit
import NostrTestSupport
import RelayCore
import StoreCore
import Testing

@testable import Store

/// Synthetic events (R12) with ties, replaceable and addressable kinds, deletions and tags of every sort.
enum Synthetic {
  static let authors = (0..<3).map { TestSigner(label: "grdb-store-author-\($0)") }
  static let relays = ["wss://grdb-a.example", "wss://grdb-b.example"].map(RelayURL.init)
  static let words = ["synthetic", "Synthetic", "caf\u{E9}", "cafe\u{301}", "", "x:y"]
  static let kinds = [1, 1, 1, 7, 0, 10002, 30023, 30023, 5, 6]

  static func events(_ random: inout SeededRandom, count: Int) -> [Event] {
    var made: [Event] = []
    for index in 0..<count {
      let author = authors[pick(&random, authors.count)]
      let kind = kinds[pick(&random, kinds.count)]
      var tags: [NostrKit.Tag] = []
      for _ in 0..<pick(&random, 4) { tags.append(tag(&random, earlier: made)) }
      if kind == 30023, random.int64(in: 0...3) > 0 { tags.insert(["d", words[pick(&random, 4)]], at: 0) }
      let second = 1_000 + random.int64(in: 0...30)
      made.append(author.sign(createdAt: second, kind: kind, tags: tags, content: "synthetic \(index)"))
    }
    return made
  }

  static func tag(_ random: inout SeededRandom, earlier: [Event]) -> NostrKit.Tag {
    let word = words[pick(&random, words.count)]
    switch random.int64(in: 0...8) {
    case 0:
      return ["e", earlier.isEmpty ? String(repeating: "0", count: 64) : earlier[pick(&random, earlier.count)].id.hex]
    case 1: return ["p", authors[pick(&random, authors.count)].publicKey.hex, "wss://hint.example"]
    case 2: return ["t", word]
    case 3: return ["d", word]
    case 4: return ["a", "30023:\(authors[pick(&random, authors.count)].publicKey.hex):\(word)"]
    case 5: return ["imeta", "url https://media.example/\(word)"]
    case 6: return ["e"]
    case 7: return ["T", word]
    default: return ["t", word, "second value is not indexed"]
    }
  }

  static func pick(_ random: inout SeededRandom, _ count: Int) -> Int {
    Int(random.int64(in: 0...Int64(count - 1)))
  }

  static func filter(_ random: inout SeededRandom, events: [Event]) -> Filter {
    var filter = Filter()
    func present() -> Bool { random.int64(in: 0...2) == 0 }
    if present() {
      filter.ids = (0..<pick(&random, 4)).map { _ in events[pick(&random, events.count)].id }
    }
    if present() { filter.authors = authors.filter { _ in random.int64(in: 0...1) == 0 }.map(\.publicKey) }
    if present() { filter.kinds = Array(Set(kinds)).sorted().filter { _ in random.int64(in: 0...2) == 0 } }
    for name in ["e", "p", "t", "d", "a", "T"] where random.int64(in: 0...5) == 0 {
      let pool = events.flatMap { $0.tags(named: name).compactMap(\.value) } + words
      filter.tagValues[name] = (0..<pick(&random, 3)).map { _ in pool[pick(&random, pool.count)] }
    }
    if present() { filter.since = 1_000 + random.int64(in: 0...30) }
    if present() { filter.until = 1_000 + random.int64(in: 0...30) }
    if present() { filter.limit = pick(&random, 12) }
    return filter
  }

  static func verified(_ events: [Event]) -> [VerifiedEvent] {
    events.compactMap { VerifiedEvent(verifying: $0) }
  }
}

struct EventStoreTests {
  /// The same batches into both stores give the same insert results, and every filter the same events in the same
  /// order: the SQL matches what `Filter.matches(_:)` and `InMemoryStore` do.
  @Test(arguments: [1, 2, 3, 4, 5] as [UInt64])
  func theStoreAnswersLikeTheInMemoryStore(seed: UInt64) throws {
    var random = SeededRandom(seed: seed)
    let events = Synthetic.events(&random, count: 90)
    let verified = Synthetic.verified(events)
    #expect(verified.count == events.count)
    var memory = InMemoryStore()
    let store = try GRDBStore()
    // Three overlapping batches from two relays and nil: duplicates and replacements across and within batches.
    let batches = [
      (Array(verified[0..<50]), Synthetic.relays[0]), (Array(verified[30..<90]), Synthetic.relays[1]),
      (Array(verified[10..<40].reversed()), nil),
    ]
    for (batch, relay) in batches {
      #expect(try store.insert(batch, from: relay) == memory.insert(batch, from: relay), "seed \(seed)")
    }
    for event in events {
      #expect(try store.event(id: event.id) == memory.event(id: event.id))
      #expect(try store.relays(seen: event.id) == memory.relays(seen: event.id))
    }
    var filters = [
      Filter(), Filter(limit: 0), Filter(ids: []), Filter(kinds: []), Filter(tagValues: ["t": []]),
      Filter(tagValues: ["t": [""]]), Filter(tagValues: ["t": ["caf\u{E9}"]]), Filter(since: 1_010, until: 1_010),
    ]
    for _ in 0..<300 { filters.append(Synthetic.filter(&random, events: events)) }
    for filter in filters {
      let expected = memory.events(matching: filter)
      #expect(try store.events(matching: filter) == expected, "seed \(seed): \(filter)")
    }
  }

  @Test func rawJSONKeepsTheReceivedBytes() throws {
    let signed = Synthetic.authors[0].sign(createdAt: 1_000, kind: 1, tags: [["t", "synthetic"]], content: "bytes")
    // Another key order, whitespace and a field this client does not know: same id, still valid.
    let text = """
      { "kind" : 1, "content":"bytes", "unknown": [1, {"a": null}],
        "tags":[ ["t","synthetic"] ], "created_at":1000, "pubkey":"\(signed.pubkey.hex)",
        "sig":"\(signed.sig.hex)", "id":"\(signed.id.hex)" }
      """
    let received = try Event(json: text)
    let verified = try #require(VerifiedEvent(verifying: received))
    let store = try GRDBStore()
    _ = try store.insert([verified], from: nil)
    let stored = try #require(try store.event(id: signed.id))
    #expect(stored.rawJSON == Array(text.utf8))
    #expect(try store.events(matching: Filter(tagValues: ["t": ["synthetic"]])).map(\.rawJSON) == [Array(text.utf8)])
  }

  @Test func aTagFilterOnAnUnindexedTagIsRefused() throws {
    let store = try GRDBStore()
    #expect(throws: GRDBStoreError.tagNotIndexed("imeta")) {
      try store.events(matching: Filter(tagValues: ["imeta": ["x"]]))
    }
  }

  @Test func aLongAuthorListIsOneArgument() throws {
    let store = try GRDBStore()
    let note = try #require(VerifiedEvent(verifying: Synthetic.authors[1].sign(createdAt: 5, kind: 1, content: "n")))
    _ = try store.insert([note], from: nil)
    let others = (0..<40_000).compactMap { PublicKey(hex: String(format: "%064x", $0)) }
    let filter = Filter(authors: others + [note.event.pubkey], kinds: [1])
    #expect(try store.events(matching: filter) == [note.event])
  }

  @Test func replacedEventsLeaveNoTagRows() throws {
    let author = Synthetic.authors[2]
    let old = try #require(
      VerifiedEvent(verifying: author.sign(createdAt: 1, kind: 3, tags: [["p", "x"]], content: "")))
    let new = try #require(
      VerifiedEvent(verifying: author.sign(createdAt: 2, kind: 3, tags: [["p", "y"]], content: "")))
    let store = try GRDBStore()
    _ = try store.insert([old], from: nil)
    _ = try store.insert([new], from: nil)
    let values = try store.database.read { try String.fetchAll($0, sql: "SELECT value FROM event_tag") }
    #expect(values == ["y"])
    #expect(try store.events(matching: Filter(tagValues: ["p": ["x"]])).isEmpty)
  }

  /// The indexes the timeline's queries need are used by the SQL `events(matching:)` runs (author and kind, kind, tag,
  /// time order).
  @Test func queriesUseTheIndexes() throws {
    let store = try GRDBStore()
    func plan(_ filter: Filter) throws -> String {
      var limited = filter
      limited.limit = 20
      let query = try GRDBStore.query(limited)
      return try store.database.read { db in
        try Row.fetchAll(db, sql: "EXPLAIN QUERY PLAN " + query.sql, arguments: query.arguments)
          .map { $0["detail"] as String }.joined(separator: "\n")
      }
    }
    let author = Synthetic.authors[0].publicKey
    #expect(try plan(Filter(authors: [author], kinds: [1])).contains("event_by_author"))
    #expect(try plan(Filter(kinds: [7])).contains("event_by_kind"))
    #expect(try plan(Filter(tagValues: ["e": ["x"]])).contains("event_tag_by_value"))
    #expect(try plan(Filter(since: 10)).contains("event_by_time"))
    // event_by_time is in the order events(matching:) lists (created_at DESC, id ASC): no sort step for a time range.
    #expect(try !plan(Filter(since: 10)).contains("TEMP B-TREE"))
    #expect(try !plan(Filter()).contains("TEMP B-TREE"))
  }
}
