import Foundation
import GRDB
import NostrKit
import NostrTestSupport
import RelayCore
import StoreCore
import Testing

@testable import Store

/// What a clean-up deletes and what it leaves (docs/spec.md, "Storage").
struct CleanUpTests {
  static let own = TestSigner(label: "clean-up-own")
  static let friend = TestSigner(label: "clean-up-friend")
  static let quiet = TestSigner(label: "clean-up-quiet")
  static let account = own.publicKey
  static let relay = RelayURL("wss://clean-up.example")
  static let day: Int64 = 86_400
  /// Ten days in, so that a day below a place is a time too.
  static let start: Int64 = 10 * day

  static func note(_ second: Int64, by signer: TestSigner = friend, tags: [NostrKit.Tag] = []) -> Event {
    signer.sign(createdAt: second, kind: 1, tags: tags, content: "synthetic \(second)")
  }

  static func shape(_ authors: [TestSigner]?, kinds: [Int]? = [1, 6], tags: [String: [String]] = [:]) -> FilterShape {
    Filter(authors: authors?.map(\.publicKey), kinds: kinds, tagValues: tags).shape
  }

  static func policy(
    before: Int64, shownDownTo: Int64? = nil, from: Int64 = .min, limit: Int = RetentionPolicy.stepLimit
  ) -> RetentionPolicy {
    RetentionPolicy(before: before, accounts: [account], shownDownTo: shownDownTo, from: from, limit: limit)
  }

  static func times(_ store: GRDBStore) throws -> [Int64] {
    try store.events(matching: Filter(kinds: [1])).map(\.createdAt).sorted()
  }

  @Test func onlyPostsRepostsReactionsAndZapsGo() throws {
    let store = try GRDBStore()
    let going = [1, 6, 7, 16, 20, 21, 22, 1068, 1111, 9735, 9802, 30_023].map {
      Self.friend.sign(createdAt: 100, kind: $0, content: "")
    }
    let staying = [0, 3, 4, 5, 1059, 10_000, 10_002, 30_000, 30_078, 1984].enumerated().map {
      index, kind in
      Self.friend.sign(
        createdAt: 100 + Int64(index), kind: kind, tags: kind >= 30_000 ? [["d", "\(kind)"]] : [], content: "")
    }
    let newer = Self.note(500)
    _ = try store.ingest(going + staying + [newer], from: Self.relay)
    let report = try store.evict(Self.policy(before: 500))
    #expect(Set(report.evicted) == Set(going.map(\.id)))
    #expect(report.through == 100 && report.isDone)
    for event in going {
      #expect(try store.event(id: event.id) == nil)
      #expect(try store.relays(seen: event.id).isEmpty, "relay records go with the event")
    }
    for event in staying + [newer] { #expect(try store.event(id: event.id) != nil, "\(event.kind)") }
    let orphanTags = try store.database.read {
      try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM event_tag WHERE event_seq NOT IN (SELECT seq FROM event)")
    }
    #expect(orphanTags == 0)
  }

  /// The posts that stay whatever their age, and one like each that goes.
  @Test func whatTheAccountHasToDoWithStays() throws {
    let store = try GRDBStore()
    let old = (0..<14).map { Self.note(100 + Int64($0)) }
    let own = [
      Self.note(90, by: Self.own),
      Self.note(91, by: Self.own, tags: [["e", old[0].id.hex, "", "root"], ["e", old[1].id.hex, "", "reply"]]),
      Self.own.sign(createdAt: 92, kind: 7, tags: [["e", old[2].id.hex]], content: "+"),
      Self.own.sign(createdAt: 93, kind: 6, tags: [["e", old[3].id.hex]], content: ""),
      Self.note(94, by: Self.own, tags: [["q", old[4].id.hex]]),
      Self.own.sign(createdAt: 95, kind: 10_003, tags: [["e", old[5].id.hex]], content: ""),
    ]
    let hex = Self.account.hex
    let naming = [
      Self.note(80, tags: [["p", hex]]),
      Self.friend.sign(createdAt: 81, kind: 7, tags: [["e", own[0].id.hex], ["p", hex]], content: "+"),
      // The account paid for this one.
      Self.quiet.sign(createdAt: 82, kind: 9735, tags: [["e", old[6].id.hex], ["P", hex]], content: ""),
    ]
    let pins = Self.quiet.sign(createdAt: 83, kind: 10_001, tags: [["e", old[7].id.hex]], content: "")
    // New posts whose rows show old ones.
    let newer = [
      Self.note(1_000, tags: [["q", old[8].id.hex]]),
      Self.quiet.sign(createdAt: 1_001, kind: 6, tags: [["e", old[9].id.hex]], content: ""),
    ]
    _ = try store.ingest(old + own + naming + [pins] + newer, from: Self.relay)
    try store.saveDraft("an answer", at: .reply(to: old[10].id), account: Self.account)
    try store.saveDraft("a quote", at: .quote(of: old[11].id), account: Self.account)
    var policy = Self.policy(before: 500)
    policy.keptEvents = [old[12].id]
    let estimate = try store.estimate(policy, size: store.size())
    let report = try store.evict(policy)
    #expect(report.evicted == [old[13].id])
    #expect(estimate.count == 1, "what is said before is what goes")
  }

  /// A page of a post shows its replies and counts what people did with it, however old all of it is. A post on its way
  /// to more relays is still to be sent, and what is known of how one went out does not go with a post.
  @Test func whatAnOpenPostsPageAndTheSendingNeedStays() throws {
    let store = try GRDBStore()
    let (opened, sentOn, gone) = (Self.note(100), Self.note(101), Self.note(102))
    let own = Self.note(103, by: Self.own)
    let about = [
      Self.note(110, by: Self.quiet, tags: [["e", opened.id.hex, "", "root"]]),
      Self.quiet.sign(createdAt: 111, kind: 6, tags: [["e", opened.id.hex]], content: ""),
      Self.quiet.sign(createdAt: 112, kind: 7, tags: [["e", opened.id.hex]], content: "+"),
      Self.quiet.sign(createdAt: 113, kind: 9735, tags: [["e", opened.id.hex]], content: ""),
    ]
    let toAnother = Self.quiet.sign(createdAt: 114, kind: 7, tags: [["e", gone.id.hex]], content: "+")
    _ = try store.ingest([opened, sentOn, gone, own, toAnother] + about, from: Self.relay)
    let relays = [OutboxRelay(relay: Self.relay)]
    let entry = OutboxEntry(
      event: sentOn, createdAt: 200, relays: relays, isPlanned: true, account: Self.account, isBroadcast: true)
    _ = try store.insert(#require(VerifiedEvent(verifying: sentOn)), outbox: entry, dropping: [])
    try store.keep(Delivery(id: own.id, relays: relays, endedAt: 104), account: Self.account)
    var policy = Self.policy(before: 500)
    policy.keptEvents = [opened.id]
    #expect(Set(try store.evict(policy).evicted) == [gone.id, toAnother.id])
    #expect(try store.outbox(account: Self.account).map(\.id) == [sentOn.id])
    #expect(try store.deliveries(account: Self.account).map(\.id) == [own.id])
    #expect(try store.relays(seen: own.id) == [Self.relay])
  }

  // MARK: The reading place

  /// A day below the oldest place of any timeline everything stays, whatever kind of row says where that is.
  @Test func nothingGoesFromADayBelowAReadingPlace() throws {
    let place = Self.start
    let posts = [place - 2 * Self.day, place - Self.day - 1, place - Self.day, place, place + 5 * Self.day].map {
      Self.note($0)
    }
    let cursor = TimelineCursor(createdAt: place, id: posts[3].id)
    let marker = TimelineReadState(marker: cursor)
    let newest = TimelineCursor(createdAt: place + 5 * Self.day, id: posts[4].id)
    let unread = TimelineReadState(marker: newest, unreadRange: UnreadRange(upper: newest, lower: cursor))
    let gone = Self.note(1).id
    let account = Self.account
    let places: [(String, (GRDBStore) throws -> Void)] = [
      ("anchor", { try $0.saveAnchor(.init(eventID: posts[3].id, offset: 0), account: account, timeline: "home") }),
      (
        "another timeline",
        { try $0.saveAnchor(.init(eventID: posts[3].id, offset: 0), account: account, timeline: "x") }
      ),
      ("marker", { try $0.saveReadState(marker, account: account, timeline: "home") }),
      ("oldest unread", { try $0.saveReadState(unread, account: account, timeline: "home") }),
      (
        "a place whose post is gone",
        {
          try $0.saveReadState(marker, account: account, timeline: "home")
          try $0.saveAnchor(.init(eventID: gone, offset: 0), account: account, timeline: "home")
        }
      ),
    ]
    for (name, save) in places {
      let store = try GRDBStore()
      _ = try store.ingest(posts, from: Self.relay)
      try save(store)
      let policy = Self.policy(before: place + 9 * Self.day)
      let estimate = try store.estimate(policy, size: store.size())
      #expect(estimate.count == 2 && estimate.heldSince == place - Self.day, "\(name)")
      #expect(try store.evict(policy).evicted.count == 2, "\(name)")
      #expect(try Self.times(store).first == place - Self.day, "\(name)")
    }
    // A list on screen reaches further down than any stored place.
    let store = try GRDBStore()
    _ = try store.ingest(posts, from: Self.relay)
    _ = try store.evict(Self.policy(before: place + 9 * Self.day, shownDownTo: place))
    #expect(try Self.times(store).first == place - Self.day)
  }

  @Test func aPlaceNobodyKnowsTheTimeOfHoldsEverything() throws {
    let store = try GRDBStore()
    _ = try store.ingest([Self.note(100)], from: Self.relay)
    try store.saveAnchor(.init(eventID: Self.note(1).id, offset: 0), account: Self.account, timeline: "home")
    // The marker of another timeline says nothing about it.
    try store.saveReadState(
      TimelineReadState(marker: TimelineCursor(createdAt: Self.start, id: Self.note(1).id)), account: Self.account,
      timeline: "x")
    let policy = Self.policy(before: Self.start)
    #expect(try store.estimate(policy, size: store.size()).isHeldWhole)
    #expect(try store.evict(policy) == RetentionReport())
    #expect(try Self.times(store) == [100])
  }

  // MARK: Coverage and gaps

  /// The coverage of one person lies in many shapes. Cut one by one, a person nothing was deleted of would keep an old
  /// stretch in one and lose the one after it in another: a hole, and so a gap nobody has.
  @Test func theCoverageOfPeopleIsCutTogether() throws {
    let store = try GRDBStore()
    _ = try store.ingest([Self.note(150), Self.note(400)], from: Self.relay)
    let shapes: [(FilterShape, (before: ClosedRange<Int64>, after: [ClosedRange<Int64>]))] = [
      (Self.shape([Self.quiet]), (0...120, [])),
      (Self.shape([Self.quiet, Self.friend]), (121...1_000, [151...1_000])),
      (Self.shape([Self.quiet, Self.own]), (300...900, [300...900])),
      // Nothing of these went.
      (Self.shape([Self.friend], kinds: [0, 3, 10_002]), (0...1_000, [0...1_000])),
      (Self.shape(nil, kinds: [1_059], tags: ["p": [Self.account.hex]]), (0...1_000, [0...1_000])),
      (Self.shape(nil, tags: ["p": [Self.account.hex]]), (0...1_000, [0...1_000])),
      // Something of this did.
      (Self.shape(nil), (0...1_000, [151...1_000])),
    ]
    for (shape, ranges) in shapes {
      try store.recordCompleted(
        CoverageInterval(
          relay: Self.relay, shape: shape, since: ranges.before.lowerBound, until: ranges.before.upperBound),
        account: Self.account)
    }
    let report = try store.evict(Self.policy(before: 200))
    #expect(report.evicted.count == 1 && report.shrunkCoverage == 3)
    for (shape, ranges) in shapes {
      #expect(
        try store.completedIntervals(relay: Self.relay, shape: shape, account: Self.account) == ranges.after, "\(shape)"
      )
    }
  }

  /// A stored shape that does not decode (a kind outside 0-65535 encodes but does not decode) does not stop a clean-up:
  /// it is reported and, since nobody can tell what it matches, cut as if it matched everything deleted.
  @Test func anUndecodableShapeIsReportedAndCut() throws {
    let store = try GRDBStore()
    _ = try store.ingest([Self.note(150), Self.note(400)], from: Self.relay)
    let broken = Self.shape(nil, kinds: [70_000])
    try store.recordCompleted(
      CoverageInterval(relay: Self.relay, shape: broken, since: 0, until: 1_000), account: Self.account)
    let report = try store.evict(Self.policy(before: 200))
    #expect(try report.undecodableShapes == [GRDBStore.text(of: broken)])
    #expect(try store.completedIntervals(relay: Self.relay, shape: broken, account: Self.account) == [151...1_000])
  }

  /// A timeline of the user's own says how far down it went; its gaps start there. One that went below what is left
  /// starts above it from the step on that deleted it.
  @Test func aTimelinesDepthRisesWithTheStepThatDeletes() throws {
    let store = try GRDBStore()
    _ = try store.ingest([Self.note(150), Self.note(180), Self.note(400)], from: Self.relay)
    try store.saveDepth(100, of: "deep", account: Self.account)
    try store.saveDepth(300, of: "shallow", account: Self.account)
    let first = try store.evict(Self.policy(before: 200, limit: 1))
    #expect(first.through == 150 && !first.isDone)
    #expect(try store.depth(of: "deep", account: Self.account) == 151)
    let second = try store.evict(Self.policy(before: 200, from: 150, limit: 1))
    #expect(second.through == 180)
    #expect(try store.depth(of: "deep", account: Self.account) == 181)
    #expect(try store.depth(of: "shallow", account: Self.account) == 300)
  }

  // MARK: Steps

  /// A clean-up that ends after any of its steps leaves a whole store, and the next one goes on from the oldest.
  @Test func aCleanUpBrokenOffLeavesWholeSteps() throws {
    let store = try GRDBStore()
    // Two in the same second, across the end of a step.
    let seconds: [Int64] = [10, 20, 30, 30, 40, 50, 60, 70]
    let posts = seconds.enumerated().map { index, second in
      Self.friend.sign(createdAt: second, kind: 1, content: "synthetic \(index)")
    }
    _ = try store.ingest(posts, from: Self.relay)
    let shape = Self.shape([Self.friend])
    try store.recordCompleted(
      CoverageInterval(relay: Self.relay, shape: shape, since: 0, until: 100), account: Self.account)
    let first = try store.evict(Self.policy(before: 65, limit: 3))
    #expect(first.evicted.count == 3 && first.through == 30 && !first.isDone)
    #expect(try Self.times(store) == [30, 40, 50, 60, 70])
    #expect(try store.completedIntervals(relay: Self.relay, shape: shape, account: Self.account) == [31...100])
    // Broken off here. The next one starts anew.
    var policy = Self.policy(before: 65, limit: 3)
    var steps = 0
    while true {
      steps += 1
      let report = try store.evict(policy)
      policy.from = report.through ?? policy.from
      if report.isDone { break }
    }
    #expect(steps == 2)
    #expect(try Self.times(store) == [70])
    #expect(try store.completedIntervals(relay: Self.relay, shape: shape, account: Self.account) == [61...100])
  }

  /// One step never deletes half of what it says: an error rolls it back.
  @Test func aStepThatFailsDeletesNothing() throws {
    let store = try GRDBStore()
    _ = try store.ingest([Self.note(150)], from: Self.relay)
    let shape = Self.shape([Self.friend])
    try store.recordCompleted(
      CoverageInterval(relay: Self.relay, shape: shape, since: 0, until: 1_000), account: Self.account)
    struct Broken: Error {}
    #expect(throws: Broken.self) {
      _ = try store.evict(Self.policy(before: 200)) { _ in throw Broken() }
    }
    #expect(try Self.times(store) == [150])
    #expect(try store.completedIntervals(relay: Self.relay, shape: shape, account: Self.account) == [0...1_000])
  }
}

/// What the store says it takes, and how it gives room back.
struct StoreSizeTests {
  static let relay = RelayURL("wss://clean-up.example")

  /// Files are only given back by a store in one.
  static func file() -> URL {
    FileManager.default.temporaryDirectory.appending(path: "clean-up-\(UUID().uuidString).sqlite")
  }

  static func bytes(_ file: URL) throws -> Int64 {
    let attributes = try FileManager.default.attributesOfItem(atPath: file.path(percentEncoded: false))
    return try #require((attributes[.size] as? NSNumber)?.int64Value)
  }

  static func fill(_ store: GRDBStore, posts: Int = 1_500) throws {
    let friend = CleanUpTests.friend
    let text = String(repeating: "synthetic ", count: 30)
    let events = (0..<posts).map { friend.sign(createdAt: Int64($0), kind: 1, content: "\($0) \(text)") }
    let others = [
      friend.sign(createdAt: 1, kind: 0, content: text), friend.sign(createdAt: 2, kind: 1_059, content: text),
      friend.sign(createdAt: 3, kind: 5, content: text),
    ]
    _ = try store.ingest(events + others, from: relay)
  }

  @Test func thePartsAddUpToTheFile() throws {
    let file = Self.file()
    defer { try? FileManager.default.removeItem(at: file) }
    let store = try GRDBStore(path: file.path(percentEncoded: false))
    #expect(try store.size().parts[.posts] == 0, "an empty store has a size too")
    try Self.fill(store)
    let size = try store.size()
    #expect(try size.file == Self.bytes(file))
    #expect(size.parts.values.reduce(0, +) + size.unused == size.file)
    let posts = try #require(size.parts[.posts])
    #expect(posts > size.file / 2)
    for part in StoreSize.Part.allCases where part != .posts {
      #expect((size.parts[part] ?? 0) > 0 && (size.parts[part] ?? 0) < posts, "\(part)")
    }
    let half = try store.estimate(CleanUpTests.policy(before: 750), size: size)
    #expect(half.count == 750)
    #expect(half.bytes > posts * 2 / 5 && half.bytes < posts * 3 / 5, "about half of the posts")
  }

  /// To its end, in steps as the app's.
  private static func cleanUp(_ store: GRDBStore, before: Int64) throws {
    while try !store.evict(CleanUpTests.policy(before: before)).isDone {}
  }

  @Test func aNewFileShrinksInSmallSteps() throws {
    let file = Self.file()
    defer { try? FileManager.default.removeItem(at: file) }
    let store = try GRDBStore(path: file.path(percentEncoded: false))
    try Self.fill(store)
    let before = try Self.bytes(file)
    try Self.cleanUp(store, before: 1_400)
    let unused = try store.size().unused
    #expect(try Self.bytes(file) == before && unused > 0)
    while try store.giveBack() {}
    #expect(try Self.bytes(file) <= before - unused)
    #expect(try store.size().unused == 0)
    #expect(try CleanUpTests.times(store).count == 100)
  }

  /// A file from before the store could give room back: only writing it anew does, and from then on it can too.
  @Test func anOlderFileIsWrittenAnew() throws {
    let file = Self.file()
    defer { try? FileManager.default.removeItem(at: file) }
    let older = try DatabaseQueue(path: file.path(percentEncoded: false))
    try Schema.migrator.migrate(older)
    try older.close()
    let store = try GRDBStore(path: file.path(percentEncoded: false))
    try Self.fill(store)
    let before = try Self.bytes(file)
    try Self.cleanUp(store, before: 700)
    #expect(try !store.giveBack())
    #expect(try Self.bytes(file) == before)
    try store.compact()
    #expect(try Self.bytes(file) < before)
    #expect(try CleanUpTests.times(store).count == 800)
    try Self.cleanUp(store, before: 1_400)
    while try store.giveBack() {}
    #expect(try store.size().unused == 0)
  }
}
