import NostrKit
import NostrTestSupport
import RelayCore
import StoreCore

/// The behaviour every implementation of the store protocols must show. The in-memory store runs it now; the GRDB
/// store (M2b-4) runs the same cases. A case throws `StoreConformance.Failure` on the first broken expectation.
///
/// Usage in a test target:
///
///     @Test(arguments: StoreConformance.caseNames)
///     func conformance(_ name: String) throws {
///       var store = MyStore()
///       try StoreConformance.run(name, on: &store)
///     }
public enum StoreConformance {
  public struct Failure: Error, CustomStringConvertible {
    public let description: String
  }

  public static var caseNames: [String] { cases.map(\.name) }

  public static func run<Store: SyncStore>(_ name: String, on store: inout Store) throws {
    guard let entry = cases.first(where: { $0.name == name }) else { throw Failure(description: "no case \(name)") }
    try entry.run(&store)
  }

  private struct Case {
    let name: String
    let run: (inout any SyncStore) throws -> Void

    func run<Store: SyncStore>(_ store: inout Store) throws {
      var erased: any SyncStore = store
      try run(&erased)
      if let back = erased as? Store { store = back }
    }
  }

  static func check(_ condition: Bool, _ message: String) throws {
    if !condition { throw Failure(description: message) }
  }

  static let author = TestSigner(label: "store-conformance-author")
  static let other = TestSigner(label: "store-conformance-other")
  static let relayA = RelayURL("wss://store-a.example")
  static let relayB = RelayURL("wss://store-b.example")
  /// The account coverage is recorded for, and a second one.
  static let account = TestSigner(label: "store-conformance-account").publicKey
  static let otherAccount = TestSigner(label: "store-conformance-other-account").publicKey

  static func verified(_ event: Event) throws -> VerifiedEvent {
    guard let verified = VerifiedEvent(verifying: event) else { throw Failure(description: "fixture did not verify") }
    return verified
  }

  static func note(_ second: Int64, _ content: String, by signer: TestSigner = author, tags: [Tag] = []) throws
    -> VerifiedEvent
  {
    try verified(signer.sign(createdAt: second, kind: 1, tags: tags, content: content))
  }

  private static var cases: [Case] {
    [
      Case(name: "insert is idempotent", run: insertIsIdempotent),
      Case(name: "relays seen are recorded for duplicates", run: relaysSeen),
      Case(name: "query is newest first with limit and id ties", run: newestFirst),
      Case(name: "query applies every filter condition", run: filterConditions),
      Case(name: "a timeline read lists what the query lists", run: timelineRead),
      Case(name: "replaceable kinds keep the newest", run: replaceableKinds),
      Case(name: "addressable kinds keep the newest per d tag", run: addressableKinds),
      Case(name: "d tags compare by their bytes", run: dTagBytes),
      Case(name: "filter shapes are recorded per relay", run: filterShapes),
      Case(name: "completed intervals merge per relay and shape", run: completedIntervals),
      Case(name: "coverage is kept per account", run: coveragePerAccount),
      Case(name: "a withdrawal cuts every shape that may hold its events", run: withdrawal),
      Case(name: "filter shapes compare tag values by their bytes", run: filterShapeBytes),
      Case(name: "a timeline page reads both ways from its cursor", run: timelinePages),
      Case(name: "700 posts in one second page with none lost or repeated", run: tiedSecondPages),
      Case(name: "a timeline count leaves out only posts their own author deleted", run: countDeletions),
      Case(name: "a timeline count reads its range, the marker and the unread range, capped", run: countRanges),
    ]
  }

  private static func insertIsIdempotent(_ store: inout any SyncStore) throws {
    let first = try note(100, "a")
    let second = try note(200, "b")
    let result = try store.insert([first, second], from: relayA)
    try check(result.inserted == [first.id, second.id], "both inserted")
    let again = try store.insert([first], from: relayA)
    try check(again.inserted.isEmpty && again.duplicates == [first.id], "second insert is a duplicate")
    try check(store.events(matching: Filter(kinds: [1])).count == 2, "two events stored")
    try check(store.event(id: first.id) == first.event, "lookup by id returns the event")
    try check(store.event(id: try note(300, "c").id) == nil, "unknown id is absent")
  }

  private static func relaysSeen(_ store: inout any SyncStore) throws {
    let event = try note(100, "a")
    _ = try store.insert([event], from: relayA)
    _ = try store.insert([event], from: relayB)
    _ = try store.insert([event], from: nil)
    try check(store.relays(seen: event.id) == [relayA, relayB], "both relays recorded")
    // A relay that says in a comparison what it has counts as one that sent it, but not for what is not stored.
    let (other, absent) = (try note(200, "b"), try note(300, "c"))
    _ = try store.insert([other], from: relayA)
    try store.noteSeen([other.id, absent.id], on: relayB)
    try check(store.relays(seen: other.id) == [relayA, relayB], "the second relay is noted")
    try check(store.relays(seen: absent.id).isEmpty, "nothing is noted of what is not stored")
    let known = try store.known(matching: Filter(kinds: [1], since: 150))
    try check(known.map(\.id) == [other.id] && known.first?.createdAt == 200, "known by time and id")
  }

  private static func newestFirst(_ store: inout any SyncStore) throws {
    let events = try [note(100, "a"), note(300, "b"), note(200, "c"), note(300, "d"), note(300, "e")]
    _ = try store.insert(events, from: relayA)
    let expected = events.map(\.event).sorted(by: Event.listedBefore)
    try check(store.events(matching: Filter(kinds: [1])) == expected, "newest first, ties by lower id first")
    let tied = try store.events(matching: Filter(kinds: [1], limit: 3)).map(\.id)
    try check(tied == events.filter { $0.event.createdAt == 300 }.map(\.id).sorted(), "a tie lists the lower id first")
    try check(
      try store.events(matching: Filter(kinds: [1], limit: 2)) == Array(expected.prefix(2)), "limit keeps the newest")
  }

  private static func filterConditions(_ store: inout any SyncStore) throws {
    let tagged = try note(150, "tagged", tags: [["t", "synthetic"]])
    let byOther = try note(150, "other author", by: other)
    let events = try [note(100, "a"), tagged, byOther, verified(author.sign(createdAt: 150, kind: 7, content: "+"))]
    _ = try store.insert(events, from: relayA)
    try check(store.events(matching: Filter(authors: [other.publicKey], kinds: [1])) == [byOther.event], "authors")
    try check(store.events(matching: Filter(kinds: [7])).count == 1, "kinds")
    try check(store.events(matching: Filter(kinds: [1], since: 101, until: 150)).count == 2, "since and until")
    try check(store.events(matching: Filter(kinds: [1], tagValues: ["t": ["synthetic"]])) == [tagged.event], "tags")
    try check(store.events(matching: Filter(kinds: [1], search: "tagged")).isEmpty, "no stored event matches a search")
  }

  /// `timelineEvents(matching:)` may read in time order, but lists exactly what `events(matching:)` lists.
  private static func timelineRead(_ store: inout any SyncStore) throws {
    var events: [VerifiedEvent] = []
    for second in [100, 200, 200, 300, 300, 300, 400] as [Int64] {
      events.append(try note(second, "author \(second) \(events.count)"))
      events.append(try note(second, "other \(second) \(events.count)", by: other))
      events.append(try verified(author.sign(createdAt: second, kind: 6, content: "")))
      events.append(try verified(other.sign(createdAt: second, kind: 7, content: "+")))
    }
    _ = try store.insert(events, from: relayA)
    let filters = [
      Filter(authors: [author.publicKey], kinds: [1, 6], limit: 4),
      Filter(authors: [author.publicKey, other.publicKey], kinds: [1, 6], limit: 5),
      Filter(authors: [author.publicKey, other.publicKey], kinds: [1, 6], until: 300, limit: 3),
      Filter(authors: [other.publicKey], kinds: [1, 7], since: 200, until: 300),
      Filter(authors: [author.publicKey], kinds: [1], limit: 100),
    ]
    for filter in filters {
      try check(try store.timelineEvents(matching: filter) == store.events(matching: filter), "timeline read \(filter)")
    }
  }

  private static func replaceableKinds(_ store: inout any SyncStore) throws {
    let old = try verified(author.sign(createdAt: 100, kind: 0, content: "{\"name\":\"old\"}"))
    let new = try verified(author.sign(createdAt: 200, kind: 0, content: "{\"name\":\"new\"}"))
    _ = try store.insert([old], from: relayA)
    let replaced = try store.insert([new], from: relayA)
    try check(replaced.inserted == [new.id] && replaced.superseded == [old.id], "newer profile replaces")
    let stale = try store.insert([old], from: relayB)
    try check(stale.superseded == [old.id] && stale.inserted.isEmpty, "older profile is not stored again")
    try check(store.events(matching: Filter(kinds: [0])) == [new.event], "one profile per author")
    let tieA = try verified(other.sign(createdAt: 300, kind: 10002, content: "a"))
    let tieB = try verified(other.sign(createdAt: 300, kind: 10002, content: "b"))
    _ = try store.insert([tieA, tieB], from: relayA)
    let winner = tieA.id < tieB.id ? tieA.event : tieB.event
    try check(store.events(matching: Filter(kinds: [10002])) == [winner], "same second: lower id wins")
  }

  private static func addressableKinds(_ store: inout any SyncStore) throws {
    let first = try verified(author.sign(createdAt: 100, kind: 30023, tags: [["d", "one"]], content: "v1"))
    let second = try verified(author.sign(createdAt: 200, kind: 30023, tags: [["d", "one"]], content: "v2"))
    let otherD = try verified(author.sign(createdAt: 50, kind: 30023, tags: [["d", "two"]], content: "x"))
    _ = try store.insert([first, otherD, second], from: relayA)
    let stored = Set(try store.events(matching: Filter(kinds: [30023])).map(\.id))
    try check(stored == [second.id, otherD.id], "newest per d tag")
  }

  /// "café" precomposed (NFC) and decomposed (NFD) are canonically equivalent Swift strings but different bytes:
  /// relays and `Filter.matches` compare bytes, so they are two addressable keys.
  private static func dTagBytes(_ store: inout any SyncStore) throws {
    let composed = try verified(author.sign(createdAt: 100, kind: 30023, tags: [["d", "caf\u{E9}"]], content: "nfc"))
    let decomposed = try verified(
      author.sign(createdAt: 200, kind: 30023, tags: [["d", "cafe\u{301}"]], content: "nfd"))
    let result = try store.insert([composed, decomposed], from: relayA)
    try check(result.inserted == [composed.id, decomposed.id] && result.superseded.isEmpty, "two keys")
    let stored = Set(try store.events(matching: Filter(kinds: [30023])).map(\.id))
    try check(stored == [composed.id, decomposed.id], "both kept")
  }

  private static func filterShapes(_ store: inout any SyncStore) throws {
    let shape = Filter(authors: [other.publicKey, author.publicKey], kinds: [1]).shape
    try store.recordFilterShape(shape, relay: relayA, account: account)
    try store.recordFilterShape(
      Filter(authors: [author.publicKey, other.publicKey], kinds: [1], limit: 5).shape, relay: relayA, account: account)
    try check(store.filterShapes(relay: relayA, account: account) == [shape], "same shape once")
    try check(store.filterShapes(relay: relayB, account: account).isEmpty, "per relay")
  }

  private static func completedIntervals(_ store: inout any SyncStore) throws {
    let shape = Filter(authors: [author.publicKey], kinds: [1]).shape
    let otherShape = Filter(authors: [other.publicKey], kinds: [1]).shape
    try store.recordCompleted(CoverageInterval(relay: relayA, shape: shape, since: 300, until: 400), account: account)
    try store.recordCompleted(CoverageInterval(relay: relayA, shape: shape, since: 100, until: 200), account: account)
    try check(
      store.completedIntervals(relay: relayA, shape: shape, account: account) == [100...200, 300...400], "sorted, apart"
    )
    try store.recordCompleted(CoverageInterval(relay: relayA, shape: shape, since: 201, until: 250), account: account)
    try check(
      store.completedIntervals(relay: relayA, shape: shape, account: account) == [100...250, 300...400],
      "adjacent merge")
    try store.recordCompleted(CoverageInterval(relay: relayA, shape: shape, since: 240, until: 350), account: account)
    try check(store.completedIntervals(relay: relayA, shape: shape, account: account) == [100...400], "overlap merges")
    try check(store.completedIntervals(relay: relayB, shape: shape, account: account).isEmpty, "per relay")
    try check(store.completedIntervals(relay: relayA, shape: otherShape, account: account).isEmpty, "per shape")
  }

  private static func coveragePerAccount(_ store: inout any SyncStore) throws {
    let shape = Filter(authors: [author.publicKey], kinds: [1]).shape
    try store.recordFilterShape(shape, relay: relayA, account: account)
    try store.recordCompleted(CoverageInterval(relay: relayA, shape: shape, since: 100, until: 200), account: account)
    try check(try store.filterShapes(relay: relayA, account: otherAccount).isEmpty, "shapes per account")
    try check(
      try store.completedIntervals(relay: relayA, shape: shape, account: otherAccount).isEmpty, "coverage per account")
    try check(
      try store.completedIntervals(relay: relayA, shape: shape, account: account) == [100...200], "own coverage")
  }

  /// A withdrawal cuts its range from every shape of its relay and account that may hold the same events, and from no
  /// other shape, relay or account; it never adds coverage.
  private static func withdrawal(_ store: inout any SyncStore) throws {
    let authorNotes = Filter(authors: [author.publicKey], kinds: [1, 5, 6]).shape
    let allNotes = Filter(kinds: [1]).shape
    let otherAuthor = Filter(authors: [other.publicKey], kinds: [1]).shape
    let reactions = Filter(authors: [author.publicKey], kinds: [7]).shape
    // An event may carry several values of one tag, so a withdrawal under `t=a` concerns `t=b` too.
    let otherTag = Filter(kinds: [1], tagValues: ["t": ["b"]]).shape
    for shape in [authorNotes, allNotes, otherAuthor, reactions, otherTag] {
      try store.recordFilterShape(shape, relay: relayA, account: account)
      try store.recordCompleted(CoverageInterval(relay: relayA, shape: shape, since: 100, until: 400), account: account)
    }
    try store.recordCompleted(
      CoverageInterval(relay: relayB, shape: authorNotes, since: 100, until: 400), account: account)
    try store.recordCompleted(
      CoverageInterval(relay: relayA, shape: authorNotes, since: 100, until: 400), account: otherAccount)
    let withdrawn = Filter(authors: [author.publicKey], kinds: [1], tagValues: ["t": ["a"]]).shape
    try store.withdrawCompleted(
      CoverageInterval(relay: relayA, shape: withdrawn, since: 200, until: 300), account: account)
    let cut: [ClosedRange<Int64>] = [100...199, 301...400]
    try check(
      store.completedIntervals(relay: relayA, shape: authorNotes, account: account) == cut, "the author's notes")
    try check(store.completedIntervals(relay: relayA, shape: allNotes, account: account) == cut, "every author's notes")
    try check(store.completedIntervals(relay: relayA, shape: otherTag, account: account) == cut, "another tag value")
    try check(
      store.completedIntervals(relay: relayA, shape: otherAuthor, account: account) == [100...400], "another author")
    try check(store.completedIntervals(relay: relayA, shape: reactions, account: account) == [100...400], "other kinds")
    try check(store.completedIntervals(relay: relayB, shape: authorNotes, account: account) == [100...400], "per relay")
    try check(
      store.completedIntervals(relay: relayA, shape: authorNotes, account: otherAccount) == [100...400], "per account")
    try store.withdrawCompleted(
      CoverageInterval(relay: relayA, shape: withdrawn, since: 0, until: 1000), account: account)
    try check(store.completedIntervals(relay: relayA, shape: authorNotes, account: account).isEmpty, "all of it")
  }

  /// A shape's tag values compare by their bytes, as `Filter.matches` and relays compare them (decision 0002, M2b-4
  /// review): "café" precomposed and decomposed make two shapes, each with its own coverage.
  private static func filterShapeBytes(_ store: inout any SyncStore) throws {
    let composed = Filter(authors: [author.publicKey], kinds: [1], tagValues: ["t": ["caf\u{E9}"]]).shape
    let decomposed = Filter(authors: [author.publicKey], kinds: [1], tagValues: ["t": ["cafe\u{301}"]]).shape
    try check(composed != decomposed, "two shapes")
    try store.recordFilterShape(composed, relay: relayA, account: account)
    try store.recordFilterShape(decomposed, relay: relayA, account: account)
    try check(try store.filterShapes(relay: relayA, account: account) == [composed, decomposed], "both recorded")
    try store.recordCompleted(
      CoverageInterval(relay: relayA, shape: composed, since: 100, until: 200), account: account)
    try check(
      try store.completedIntervals(relay: relayA, shape: decomposed, account: account).isEmpty, "coverage per shape")
    try check(
      try store.completedIntervals(relay: relayA, shape: composed, account: account) == [100...200], "own coverage")
  }
}
