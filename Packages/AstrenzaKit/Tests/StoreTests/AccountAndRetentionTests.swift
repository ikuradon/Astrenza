import AstrenzaCore
import GRDB
import NostrKit
import NostrTestSupport
import RelayCore
import StoreCore
import Testing

@testable import Store

struct ReadMarkerAndAnchorTests {
  static let account = TestSigner(label: "grdb-marker-account").publicKey
  static let otherAccount = TestSigner(label: "grdb-marker-other").publicKey
  static let note = TestSigner(label: "grdb-marker-author").sign(createdAt: 10, kind: 1, content: "marker")

  @Test func markersAndAnchorsArePerAccountAndTimeline() throws {
    let store = try GRDBStore()
    #expect(try store.readMarker(account: Self.account, timeline: "home") == nil)
    #expect(try store.anchor(account: Self.account, timeline: "home") == nil)
    let marker = ReadMarker(eventID: Self.note.id, createdAt: Self.note.createdAt)
    let anchor = TimelineAnchor(eventID: Self.note.id, offset: -12.5)
    try store.saveReadMarker(marker, account: Self.account, timeline: "home")
    try store.saveAnchor(anchor, account: Self.account, timeline: "home")
    #expect(try store.readMarker(account: Self.account, timeline: "home") == marker)
    #expect(try store.anchor(account: Self.account, timeline: "home") == anchor)
    #expect(try store.readMarker(account: Self.otherAccount, timeline: "home") == nil, "per account")
    #expect(try store.anchor(account: Self.account, timeline: "profile") == nil, "per timeline")
    let moved = TimelineAnchor(eventID: Self.note.id, offset: 3)
    try store.saveAnchor(moved, account: Self.account, timeline: "home")
    #expect(try store.anchor(account: Self.account, timeline: "home") == moved, "a save replaces")
  }

  @Test func aDeletedTimelinesPlaceIsForgotten() throws {
    let store = try GRDBStore()
    let cursor = { (second: Int64) in TimelineCursor(createdAt: second, id: Self.note.id) }
    let state = TimelineReadState(marker: cursor(30), unreadRange: UnreadRange(upper: cursor(20), lower: cursor(10)))
    for timeline in ["home", "timeline-a"] {
      try store.saveAnchor(.init(eventID: Self.note.id, offset: 1), account: Self.account, timeline: timeline)
      try store.saveReadState(state, account: Self.account, timeline: timeline)
    }
    try store.deletePlace(account: Self.account, timeline: "timeline-a")
    #expect(try store.anchor(account: Self.account, timeline: "timeline-a") == nil)
    #expect(try store.readState(account: Self.account, timeline: "timeline-a") == TimelineReadState())
    #expect(try store.readState(account: Self.account, timeline: "home") == state)
  }

  /// Learned limits survive a relaunch through wall-clock times: the monotonic clock starts again, and an entry
  /// learned more than a lifetime ago (by the wall clock) expires.
  @Test func learnedLimitsRoundTripThroughWallClockTimes() throws {
    let store = try GRDBStore()
    let relay = RelayURL("wss://learned.example")
    let shape = Filter(authors: [TestSigner(label: "grdb-learned").publicKey], kinds: [1]).shape
    var learned = LearnedLimits()
    learned.concurrencyCap = 3
    learned.rateLevel = ["REQ": 2]
    learned.refusedShapes = [shape: 3]
    learned.classes = [.searchOnly]
    learned.learnedAt = [.concurrencyCap: .seconds(100), .shape(shape): .seconds(200), .relayClass(.searchOnly): .zero]
    // Before the relaunch: monotonic second 0 was Unix second 1_000_000.
    try store.saveLearnedLimits(learned, relay: relay) { 1_000_000 + $0.milliseconds / 1000 }
    #expect(try store.learnedLimits(relay: RelayURL("wss://other.example")) { .seconds($0) } == nil)
    // After a relaunch, monotonic second 0 is Unix second 1_000_150.
    let restored = try #require(try store.learnedLimits(relay: relay) { .seconds($0 - 1_000_150) })
    #expect(restored.concurrencyCap == 3 && restored.rateLevel == ["REQ": 2] && restored.refusedShapes == [shape: 3])
    #expect(restored.classes == [.searchOnly])
    #expect(
      restored.learnedAt == [
        .concurrencyCap: .seconds(-50), .shape(shape): .seconds(50), .relayClass(.searchOnly): .seconds(-150),
      ])
    let stored = try store.database.read { try Int64?.fetchAll($0, sql: "SELECT learned_at FROM learned_limit") }
    #expect(stored.compactMap { $0 }.sorted() == [1_000_000, 1_000_100, 1_000_200], "wall-clock seconds are stored")
    // A week later by the wall clock, everything dated has expired.
    let later = Instant.zero + LearnedLimits.lifetime + .seconds(200)
    let expired = try #require(restored.expired(at: later))
    #expect(expired.concurrencyCap == nil && expired.refusedShapes.isEmpty && expired.classes.isEmpty)
  }
}

struct DeletionRequestTests {
  static let author = TestSigner(label: "grdb-deletion-author")
  static let stranger = TestSigner(label: "grdb-deletion-stranger")

  @Test func deletionRequestsAreFoundByTargetIDAndCoordinate() throws {
    let store = try GRDBStore()
    let note = Self.author.sign(createdAt: 100, kind: 1, content: "to delete")
    let article = Self.author.sign(createdAt: 100, kind: 30023, tags: [["d", "a:b"]], content: "article")
    let coordinate = EventCoordinate(kind: 30023, pubkey: Self.author.publicKey, identifier: "a:b")
    let request = Self.author.sign(
      createdAt: 200, kind: 5,
      tags: [["e", note.id.hex], ["a", coordinate.description], ["e", "not-an-id"], ["k", "1"]], content: "")
    // Someone else's request for the same note is stored too: the materializer applies the same-author rule.
    let foreign = Self.stranger.sign(createdAt: 300, kind: 5, tags: [["e", note.id.hex]], content: "")
    let report = try store.ingest([note, article, request, foreign], from: nil)
    #expect(report.inserted.count == 4)
    let byID = try store.deletionRequests(targeting: note.id)
    #expect(byID.map(\.id) == [foreign.id, request.id])
    #expect(byID.map(\.author) == [Self.stranger.publicKey, Self.author.publicKey])
    #expect(byID.map(\.createdAt) == [300, 200])
    #expect(
      try store.deletionRequests(targeting: coordinate)
        == [DeletionRequest(id: request.id, author: Self.author.publicKey, createdAt: 200)])
    #expect(try store.deletionRequests(targeting: article.id).isEmpty)
  }
}

struct RetentionTests {
  static let own = TestSigner(label: "grdb-retention-own")
  static let followed = TestSigner(label: "grdb-retention-followed")
  static let stranger = TestSigner(label: "grdb-retention-stranger")
  static let account = own.publicKey
  static let otherAccount = TestSigner(label: "grdb-retention-other-account").publicKey
  static let relay = RelayURL("wss://retention.example")

  /// Old and new notes by each author, an old reaction, an old profile and an old deletion request.
  static func fixture() throws -> (GRDBStore, [Event]) {
    let store = try GRDBStore()
    var events: [Event] = []
    for signer in [own, followed, stranger] {
      for second in [100, 300, 450, 700, 900] as [Int64] {
        events.append(signer.sign(createdAt: second, kind: 1, tags: [["t", "synthetic"]], content: "\(second)"))
      }
      events.append(signer.sign(createdAt: 400, kind: 7, tags: [["e", events[0].id.hex]], content: "+"))
      events.append(signer.sign(createdAt: 50, kind: 0, content: "{}"))
    }
    let strangerNote = events.first { $0.pubkey == stranger.publicKey && $0.createdAt == 300 }
    let deletion = try #require(strangerNote).id
    events.append(stranger.sign(createdAt: 120, kind: 5, tags: [["e", deletion.hex]], content: ""))
    let report = try store.ingest(events, from: relay)
    #expect(report.inserted.count == events.count)
    return (store, events)
  }

  static func shape(_ authors: [TestSigner]?, kinds: [Int]? = [1], tags: [String: [String]] = [:]) -> FilterShape {
    Filter(authors: authors?.map(\.publicKey), kinds: kinds, tagValues: tags).shape
  }

  @Test func evictionKeepsOwnFollowedDeletionsAndKeptEvents() throws {
    let (store, events) = try Self.fixture()
    let keptNote = try #require(events.first { $0.pubkey == Self.stranger.publicKey && $0.createdAt == 100 })
    let report = try store.evict(
      RetentionPolicy(
        before: 500, accounts: [Self.own.publicKey], keptAuthors: [Self.followed.publicKey], keptKinds: [0],
        keptEvents: [keptNote.id]))
    let expected = events.filter { event in
      event.pubkey == Self.stranger.publicKey && event.createdAt < 500 && event.kind != 0 && event.kind != 5
        && event.id != keptNote.id
    }
    #expect(Set(report.evicted) == Set(expected.map(\.id)) && report.evicted.count == 3)
    #expect(report.evicted == expected.sorted(by: Event.listedBefore).map(\.id), "newest first")
    for event in events {
      let evicted = expected.contains(event)
      #expect(try (store.event(id: event.id) == nil) == evicted, "\(event.kind) \(event.createdAt)")
      #expect(try store.relays(seen: event.id).isEmpty == evicted, "relay records go with the event")
    }
    // The deletion request stays and still names its target, which is gone.
    let deleted = try #require(events.first { $0.kind == 5 })
    let targetHex = try #require(deleted.tags.first?.value)
    let target = try #require(EventID(hex: targetHex))
    #expect(try store.event(id: target) == nil)
    #expect(try store.deletionRequests(targeting: target).map(\.id) == [deleted.id])
    let orphanTags = try store.database.read {
      try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM event_tag WHERE event_seq NOT IN (SELECT seq FROM event)")
    }
    #expect(orphanTags == 0)
  }

  @Test func evictionShrinksTheCoverageOfAffectedShapes() throws {
    let (store, events) = try Self.fixture()
    let strangerNotes = Self.shape([Self.stranger])
    let followedNotes = Self.shape([Self.followed])
    let allNotes = Self.shape(nil)
    let tagged = Self.shape(nil, kinds: nil, tags: ["t": ["synthetic"]])
    let reactions = Self.shape([Self.stranger], kinds: [7])
    let profiles = Self.shape([Self.stranger], kinds: [0])
    let shapes = [strangerNotes, followedNotes, allNotes, tagged, reactions, profiles]
    for account in [Self.account, Self.otherAccount] {
      for shape in shapes {
        for (since, until) in [(0, 200), (250, 1000)] as [(Int64, Int64)] {
          try store.recordCompleted(
            CoverageInterval(relay: Self.relay, shape: shape, since: since, until: until), account: account)
        }
      }
    }
    let report = try store.evict(
      RetentionPolicy(before: 500, accounts: [Self.own.publicKey], keptAuthors: [Self.followed.publicKey]))
    func intervals(_ shape: FilterShape, _ account: PublicKey = Self.account) throws -> [ClosedRange<Int64>] {
      try store.completedIntervals(relay: Self.relay, shape: shape, account: account)
    }
    // The stranger's newest evicted note is at 450, the reaction at 400, the profile at 50.
    #expect(try intervals(strangerNotes) == [451...1000])
    #expect(try intervals(allNotes) == [451...1000])
    #expect(try intervals(tagged) == [451...1000])
    #expect(try intervals(reactions) == [401...1000])
    #expect(try intervals(profiles) == [51...200, 250...1000], "the profile at 50 is evicted")
    #expect(try intervals(followedNotes) == [0...200, 250...1000], "nothing of the followed author was evicted")
    #expect(try intervals(strangerNotes, Self.otherAccount) == [451...1000], "every account's coverage shrinks")
    #expect(report.shrunkCoverage == 10)
    // Generic check: no remaining interval of any shape contains an evicted event that matches the shape.
    let evicted = events.filter { report.evicted.contains($0.id) }
    for account in [Self.account, Self.otherAccount] {
      for shape in shapes {
        for range in try intervals(shape, account) {
          let claimed = evicted.filter { shape.filter.matches($0) && range.contains($0.createdAt) }
          #expect(claimed.isEmpty, "\(shape) \(range) still claims \(claimed.map(\.createdAt))")
        }
      }
    }
  }

  @Test func aLaterPassWithAShorterKeepListEvictsTheFollowedAuthorsOldEvents() throws {
    let (store, _) = try Self.fixture()
    _ = try store.evict(
      RetentionPolicy(before: 500, accounts: [Self.own.publicKey], keptAuthors: [Self.followed.publicKey]))
    let second = try store.evict(RetentionPolicy(before: 200, accounts: [Self.own.publicKey]))
    let left = try store.events(matching: Filter(authors: [Self.followed.publicKey]))
    #expect(second.evicted.count == 2, "the followed author's note at 100 and profile at 50")
    #expect(left.allSatisfy { $0.createdAt >= 200 })
    let own = try store.events(matching: Filter(authors: [Self.own.publicKey]))
    #expect(own.count == 7, "own events are never evicted")
  }

  /// A stored shape that does not decode (a kind outside 0-65535 encodes but does not decode) does not stop retention:
  /// the pass reports it and, since it cannot tell whether the shape matches, cuts its coverage as if it matched every
  /// evicted event.
  @Test func anUndecodableShapeIsReportedAndCutConservatively() throws {
    let (store, _) = try Self.fixture()
    let broken = Self.shape(nil, kinds: [70_000])
    let text = try GRDBStore.text(of: broken)
    try store.recordCompleted(
      CoverageInterval(relay: Self.relay, shape: broken, since: 0, until: 1000), account: Self.account)
    try store.recordCompleted(
      CoverageInterval(relay: Self.relay, shape: Self.shape(nil), since: 0, until: 1000), account: Self.account)
    let report = try store.evict(RetentionPolicy(before: 500, accounts: [Self.own.publicKey]))
    #expect(report.undecodableShapes == [text])
    #expect(try store.completedIntervals(relay: Self.relay, shape: broken, account: Self.account) == [451...1000])
    #expect(
      try store.completedIntervals(relay: Self.relay, shape: Self.shape(nil), account: Self.account) == [451...1000])
    let later = try store.evict(RetentionPolicy(before: 800, accounts: [Self.own.publicKey]))
    #expect(later.undecodableShapes == [text] && !later.evicted.isEmpty, "later passes still run")
  }

  @Test func aPassThatEvictsNothingChangesNothing() throws {
    let (store, events) = try Self.fixture()
    try store.recordCompleted(
      CoverageInterval(relay: Self.relay, shape: Self.shape(nil), since: 0, until: 1000), account: Self.account)
    let report = try store.evict(RetentionPolicy(before: 10, accounts: []))
    #expect(report == RetentionReport())
    #expect(try store.events(matching: Filter()).count == events.count)
    #expect(
      try store.completedIntervals(relay: Self.relay, shape: Self.shape(nil), account: Self.account) == [0...1000])
  }

  /// The compaction sweep removes the relay records of superseded replaceable events (those that lost on arrival and
  /// those a newer version replaced), and nothing else.
  @Test func theCompactionSweepRemovesOnlyTheRelayRecordsOfEventsNotStored() throws {
    let store = try GRDBStore()
    let author = TestSigner(label: "grdb-compaction")
    let relayB = RelayURL("wss://compaction-b.example")
    let first = author.sign(createdAt: 10, kind: 0, content: "{}")
    let second = author.sign(createdAt: 20, kind: 0, content: "{}")
    let older = author.sign(createdAt: 5, kind: 0, content: "{}")
    let note = author.sign(createdAt: 15, kind: 1, content: "kept")
    _ = try store.ingest([first, note], from: Self.relay)
    _ = try store.ingest([second], from: relayB)
    let late = try store.ingest([older], from: relayB)
    #expect(late.superseded == [older.id], "lost on arrival")
    #expect(try store.relays(seen: first.id) == [Self.relay], "the replaced version keeps its record until the sweep")
    #expect(try store.relays(seen: older.id) == [relayB])
    #expect(try store.compactSeenRecords() == 2)
    #expect(try store.relays(seen: first.id).isEmpty && store.relays(seen: older.id).isEmpty)
    #expect(try store.relays(seen: second.id) == [relayB])
    #expect(try store.relays(seen: note.id) == [Self.relay])
    #expect(try store.compactSeenRecords() == 0, "a second sweep finds nothing")
  }

  /// One sweep removes at most `limit` relay records; the next one goes on, until none is left.
  @Test func eachSweepRemovesAtMostItsLimitAndRepeatedSweepsFinish() throws {
    let store = try GRDBStore()
    for index in 0..<25 {
      let author = TestSigner(label: "grdb-compaction-bound-\(index)")
      _ = try store.ingest([author.sign(createdAt: 10, kind: 0, content: "{}")], from: Self.relay)
      _ = try store.ingest([author.sign(createdAt: 20, kind: 0, content: "{}")], from: Self.relay)
    }
    #expect(GRDBStore.compactionLimit == 10_000)
    #expect(try store.compactSeenRecords(limit: 10) == 10)
    #expect(try store.compactSeenRecords(limit: 10) == 10)
    #expect(try store.compactSeenRecords(limit: 10) == 5)
    #expect(try store.compactSeenRecords(limit: 10) == 0)
    #expect(try store.database.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM event_seen") } == 25)
  }

  /// The bounded sweep looks at no more than its scan limit per call, goes on where it stopped, and over repeated calls
  /// removes every record of an event not stored and none of a stored one.
  @Test func aBoundedSweepScansAtMostItsLimitAndGoesOnWhereItStopped() throws {
    let store = try GRDBStore()
    var stored: Set<String> = []
    for index in 0..<25 {
      let author = TestSigner(label: "grdb-compaction-scan-\(index)")
      _ = try store.ingest([author.sign(createdAt: 10, kind: 0, content: "{}")], from: Self.relay)
      let newer = author.sign(createdAt: 20, kind: 0, content: "{}")
      _ = try store.ingest([newer], from: Self.relay)
      stored.insert(newer.id.hex)
    }
    func count() throws -> Int {
      try store.database.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM event_seen") } ?? 0
    }
    #expect(try count() == 50)
    var cursor: GRDBStore.SeenRecordKey?
    var removed: [Int] = []
    for _ in 0..<10 {
      let sweep = try store.sweepSeenRecords(after: cursor, limit: 100, scanLimit: 10)
      removed.append(sweep.removed)
      cursor = sweep.next
      if cursor == nil { break }
    }
    // Five full scans of 10, then one that finds the end of the table and starts the next pass from the start.
    #expect(removed.count == 6 && removed.allSatisfy { $0 <= 10 } && removed.last == 0, "\(removed)")
    #expect(removed.reduce(0, +) == 25)
    let left = try store.database.read { try String.fetchAll($0, sql: "SELECT event_id FROM event_seen") }
    #expect(Set(left) == stored)
    #expect(try store.sweepSeenRecords(after: nil, scanLimit: 10).removed == 0, "a new pass finds nothing")
  }

  /// The sweep after a cursor seeks in the primary key: its cost does not grow with the cursor's position.
  @Test func theSweepAfterACursorSeeksInsteadOfScanning() throws {
    let store = try GRDBStore()
    let plan = try store.database.read { db in
      try Row.fetchAll(db, sql: "EXPLAIN QUERY PLAN " + GRDBStore.sweepAfterSQL, arguments: ["", "", 1])
        .map { $0["detail"] as String }
    }
    // Measured with the old `? IS NULL OR (…) > (?, ?)` form, the plan was "SCAN s".
    #expect(plan.contains { $0.hasPrefix("SEARCH s USING PRIMARY KEY") }, "\(plan)")
    #expect(!plan.contains { $0.hasPrefix("SCAN s") }, "\(plan)")
  }

  /// A sweep that reaches its removal limit stops there, and the next one starts at the record it did not remove.
  @Test func aBoundedSweepAtItsRemovalLimitGoesOnAtTheNextOrphan() throws {
    let store = try GRDBStore()
    for index in 0..<5 {
      let author = TestSigner(label: "grdb-compaction-stop-\(index)")
      _ = try store.ingest([author.sign(createdAt: 10, kind: 0, content: "{}")], from: Self.relay)
      _ = try store.ingest([author.sign(createdAt: 20, kind: 0, content: "{}")], from: Self.relay)
    }
    let first = try store.sweepSeenRecords(after: nil, limit: 2)
    #expect(first.removed == 2 && first.next != nil)
    let second = try store.sweepSeenRecords(after: first.next, limit: 2)
    #expect(second.removed == 2 && second.next != nil)
    let third = try store.sweepSeenRecords(after: second.next, limit: 2)
    #expect(third.removed == 1 && third.next == nil)
    #expect(try store.database.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM event_seen") } == 5)
  }

  /// A kind 5 request whose target a newer replaceable event superseded: the sweep removes the target's relay record
  /// (decision 0002: it needs no protection), and the kind 5 event, its relay record and its `deletion_target` row,
  /// which stop the target coming back, all stay.
  @Test func theSweepKeepsADeletionRequestAndItsTargetRowWhenTheTargetWasSuperseded() throws {
    let store = try GRDBStore()
    let author = TestSigner(label: "grdb-compaction-deletion")
    let target = author.sign(createdAt: 10, kind: 0, content: "{}")
    let deletion = author.sign(createdAt: 12, kind: 5, tags: [["e", target.id.hex]], content: "")
    let newer = author.sign(createdAt: 20, kind: 0, content: "{}")
    _ = try store.ingest([target], from: Self.relay)
    _ = try store.ingest([deletion], from: Self.relay)
    _ = try store.ingest([newer], from: Self.relay)
    #expect(try store.event(id: target.id) == nil)
    try store.compactSeenRecords()
    #expect(try store.relays(seen: target.id).isEmpty)
    #expect(try store.event(id: deletion.id) != nil)
    #expect(try store.relays(seen: deletion.id) == [Self.relay])
    #expect(try store.deletionRequests(targeting: target.id).map(\.id) == [deletion.id])
  }
}

/// The bounded sweep's cursor across the relay records of one event.
struct SeenSweepCursorTests {
  static let relay = RelayURL("wss://retention.example")

  /// The cursor holds the relay as well as the event: one pass reaches every relay record of an event, also when a
  /// sweep stops between two of them.
  @Test func aBoundedSweepReachesEveryRelayRecordOfAnEvent() throws {
    let store = try GRDBStore()
    let other = RelayURL("wss://relay.example.org")
    for index in 0..<3 {
      let author = TestSigner(label: "grdb-compaction-relays-\(index)")
      let old = author.sign(createdAt: 10, kind: 0, content: "{}")
      _ = try store.ingest([old], from: Self.relay)
      _ = try store.ingest([old], from: other)
      _ = try store.ingest([author.sign(createdAt: 20, kind: 0, content: "{}")], from: Self.relay)
    }
    #expect(try store.database.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM event_seen") } == 9)
    var cursor: GRDBStore.SeenRecordKey?
    var sweeps = 0
    repeat {
      cursor = try store.sweepSeenRecords(after: cursor, limit: 100, scanLimit: 1).next
      sweeps += 1
    } while cursor != nil && sweeps < 20
    #expect(sweeps == 10, "nine records one by one, then the end of the table")
    #expect(try store.database.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM event_seen") } == 3)
  }
}
