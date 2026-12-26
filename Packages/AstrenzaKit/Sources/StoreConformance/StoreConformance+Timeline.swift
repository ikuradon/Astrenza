import NostrKit
import NostrTestSupport
import StoreCore

// The timeline reads of a window (decision 0005, section 6) and the read state, for every store.
extension StoreConformance {
  // MARK: Timeline reads

  /// The timeline order computed apart from `TimelineCursor`: newer first, on one second the lower id bytes first.
  static func listedBefore(_ lhs: Event, _ rhs: Event) -> Bool {
    lhs.createdAt != rhs.createdAt
      ? lhs.createdAt > rhs.createdAt : lhs.id.bytes.lexicographicallyPrecedes(rhs.id.bytes)
  }

  static func timelinePages(_ store: inout any SyncStore) throws {
    var events: [VerifiedEvent] = []
    for second in [100, 200, 200, 200, 300, 300, 400] as [Int64] {
      events.append(try note(second, "author \(second) \(events.count)"))
      events.append(try note(second, "other \(second) \(events.count)", by: other))
      events.append(try verified(author.sign(createdAt: second, kind: 6, content: "repost \(events.count)")))
      events.append(try verified(author.sign(createdAt: second, kind: 7, content: "+ \(events.count)")))
    }
    _ = try store.insert(events, from: relayA)
    let filter = Filter(authors: [author.publicKey], kinds: [1, 6])
    let all = events.map(\.event).filter(filter.matches).sorted(by: listedBefore)
    try check(all.count == 14, "fixture")
    func page(_ cursor: TimelineCursor?, _ direction: TimelineDirection, _ inclusive: Bool, _ limit: Int = 100)
      throws -> [Event]
    {
      try store.timelinePage(matching: filter, from: cursor, direction: direction, inclusive: inclusive, limit: limit)
    }
    try check(try page(nil, .older, false, 5) == Array(all.prefix(5)), "from the newest")
    try check(try page(nil, .newer, false, 5) == Array(all.reversed().prefix(5)), "from the oldest")
    for (index, event) in all.enumerated() {
      let cursor = TimelineCursor(event)
      try check(try page(cursor, .older, false) == Array(all[(index + 1)...]), "older, exclusive, at \(index)")
      try check(try page(cursor, .older, true) == Array(all[index...]), "older, inclusive, at \(index)")
      try check(try page(cursor, .newer, false) == Array(all[..<index].reversed()), "newer, exclusive, at \(index)")
      try check(try page(cursor, .newer, true) == Array(all[...index].reversed()), "newer, inclusive, at \(index)")
      try check(
        try page(cursor, .older, false, 3) == Array(all[(index + 1)...].prefix(3)), "older, limited, at \(index)")
      try check(
        try page(cursor, .newer, true, 2) == Array(all[...index].reversed().prefix(2)), "newer, limited, at \(index)")
    }
    try timelinePageEdges(store, filter: filter, all: all)
    // What another relay sent as well, whoever sent it first.
    let both = events.enumerated().filter { $0.offset % 3 == 0 }.map(\.element)
    _ = try store.insert(both, from: relayB)
    let sent = both.map(\.event).filter(filter.matches).sorted(by: listedBefore)
    let cursor = TimelineCursor(sent[1])
    let page = try store.timelinePage(
      matching: SentFilter(filter, by: [relayB]), from: cursor, direction: .older, inclusive: false, limit: 3)
    try check(page == Array(sent[2...].prefix(3)), "one relay's, older")
    let above = try store.timelinePage(
      matching: SentFilter(filter, by: [relayB]), from: cursor, direction: .newer, inclusive: true, limit: 9)
    try check(above == [sent[1], sent[0]], "one relay's, newer")
  }

  /// A cursor outside the filter or past the ends, limits that ask for nothing or everything, the filter's own bounds.
  static func timelinePageEdges(_ store: any SyncStore, filter: Filter, all: [Event]) throws {
    func page(_ cursor: TimelineCursor?, _ direction: TimelineDirection, _ inclusive: Bool, _ limit: Int = 100)
      throws -> [Event]
    {
      try store.timelinePage(matching: filter, from: cursor, direction: direction, inclusive: inclusive, limit: limit)
    }
    // A cursor of an event the filter leaves out pages by its place in the order.
    let foreign = try note(200, "other at 200 0", by: other)
    let foreignCursor = TimelineCursor(foreign.event)
    let below = all.filter { listedBefore(foreign.event, $0) }
    try check(try page(foreignCursor, .older, true) == below, "a cursor outside the filter")
    try check(
      try page(foreignCursor, .newer, true) == all.filter { listedBefore($0, foreign.event) }.reversed(),
      "a cursor outside the filter, newer")
    try check(try page(nil, .older, false, 0).isEmpty && page(nil, .newer, false, -1).isEmpty, "no page")
    try check(try page(nil, .older, false, .max) == all, "the largest limit")
    let extremes = [
      TimelineCursor(createdAt: .max, id: all[0].id), TimelineCursor(createdAt: .min, id: all[0].id),
    ]
    try check(try page(extremes[0], .older, false) == all && page(extremes[1], .newer, false) == all.reversed(), "ends")
    try check(try page(extremes[0], .newer, true).isEmpty && page(extremes[1], .older, true).isEmpty, "past the ends")
    let limited = Filter(authors: [author.publicKey], kinds: [1, 6], limit: 1)
    try check(
      try store.timelinePage(matching: limited, from: nil, direction: .older, inclusive: false, limit: 4)
        == Array(all.prefix(4)), "the filter's limit is not used")
    let bounded = Filter(authors: [author.publicKey], kinds: [1], since: 200, until: 300)
    try check(
      try store.timelinePage(matching: bounded, from: nil, direction: .newer, inclusive: false, limit: 100)
        == all.filter(bounded.matches).reversed(), "since and until")
  }

  /// Posts by two authors at one second, with neighbours, read in pages of sizes that divide nothing.
  static let tiedSecond: [VerifiedEvent] = {
    var events: [VerifiedEvent] = []
    for index in 0..<700 {
      let event = (index % 2 == 0 ? author : other).sign(createdAt: 5_000, kind: 1, content: "tied \(index)")
      if let verified = VerifiedEvent(verifying: event) { events.append(verified) }
    }
    for second in [4_999, 5_001] as [Int64] {
      if let verified = VerifiedEvent(verifying: author.sign(createdAt: second, kind: 1, content: "next \(second)")) {
        events.append(verified)
      }
    }
    return events
  }()

  static func tiedSecondPages(_ store: inout any SyncStore) throws {
    try check(tiedSecond.count == 702, "fixture")
    _ = try store.insert(tiedSecond, from: relayA)
    let both = Filter(authors: [author.publicKey, other.publicKey], kinds: [1])
    let one = Filter(authors: [author.publicKey], kinds: [1])
    for filter in [both, one] {
      let all = tiedSecond.map(\.event).filter(filter.matches).sorted(by: listedBefore)
      for limit in [64, 7] {
        for direction in [TimelineDirection.older, .newer] {
          var read: [Event] = []
          var cursor: TimelineCursor?
          for _ in 0..<1_000 {
            let page = try store.timelinePage(
              matching: filter, from: cursor, direction: direction, inclusive: false, limit: limit)
            read += page
            guard let last = page.last, page.count == limit else { break }
            cursor = TimelineCursor(last)
          }
          let expected = direction == .older ? all : all.reversed()
          try check(read == expected, "\(direction) pages of \(limit), \(filter.authors?.count ?? 0) authors")
        }
      }
    }
  }

  static func countDeletions(_ store: inout any SyncStore) throws {
    let posts = try (1...6).map { try note(Int64($0) * 100, "post \($0)") }
    let otherPosts = try (1...2).map { try note(Int64($0) * 100 + 50, "other post \($0)", by: other) }
    func deletion(_ target: VerifiedEvent, by signer: TestSigner, at second: Int64) throws -> VerifiedEvent {
      try verified(signer.sign(createdAt: second, kind: 5, tags: [["e", target.id.hex]], content: ""))
    }
    // The author's own deletion arrives before its post; the others after.
    let own = try deletion(posts[1], by: author, at: 900)
    _ = try store.insert([own], from: relayA)
    _ = try store.insert(posts + otherPosts, from: relayA)
    _ = try store.insert(
      [
        try deletion(posts[2], by: other, at: 901), try deletion(otherPosts[0], by: other, at: 902),
        try deletion(otherPosts[1], by: author, at: 903),
      ], from: relayA)
    func count(_ filter: Filter) throws -> Int {
      try store.timelineCount(matching: filter, between: TimelineRange(), newerThan: nil, unreadRange: nil, cap: 100)
    }
    try check(try count(Filter(authors: [author.publicKey], kinds: [1])) == 5, "the author's own deletion hides")
    try check(
      try count(Filter(authors: [author.publicKey, other.publicKey], kinds: [1])) == 6,
      "another author's deletion keeps the post")
    try check(
      try store.timelinePage(
        matching: Filter(authors: [author.publicKey], kinds: [1]), from: nil, direction: .older, inclusive: false,
        limit: 100
      ).count == 6, "a page lists deleted posts")
  }

  static func countRanges(_ store: inout any SyncStore) throws {
    var posts = try (1...10).map { try note(Int64($0) * 100, "post \($0)") }
    posts += try (0..<3).map { try note(500, "tied \($0)") }
    let noise = try (1...5).map { try note(Int64($0) * 100, "noise \($0)", by: other) }
    _ = try store.insert(posts + noise, from: relayA)
    let filter = Filter(authors: [author.publicKey], kinds: [1])
    let all = posts.map(\.event).sorted(by: listedBefore)
    try check(all[5].createdAt == 500 && all[8].createdAt == 500, "fixture: four posts at 500")
    func cursor(_ index: Int?) -> TimelineCursor? { index.map { TimelineCursor(all[$0]) } }
    for upper in [nil, 0, 4, 5, 6] as [Int?] {
      for lower in [nil, 6, 8, 9, 12] as [Int?] {
        for marker in [nil, 0, 5, 7, 12] as [Int?] {
          for unread in [nil, (5, 8), (4, 12), (0, 12), (6, 7)] as [(Int, Int)?] {
            let range = unread.flatMap {
              UnreadRange(upper: TimelineCursor(all[$0.0]), lower: TimelineCursor(all[$0.1]))
            }
            try check((unread == nil) == (range == nil), "fixture: unread range \(String(describing: unread))")
            let expected = all.indices.filter { index in
              guard index > (upper ?? -1), index < (lower ?? all.count) else { return false }
              guard marker != nil || unread != nil else { return true }
              return index < (marker ?? -1) || (unread.map { index > $0.0 && index < $0.1 } ?? false)
            }.count
            let between = TimelineRange(upper: cursor(upper), lower: cursor(lower))
            let counted = try store.timelineCount(
              matching: filter, between: between, newerThan: cursor(marker), unreadRange: range, cap: 100)
            let place =
              "range \(String(describing: upper))-\(String(describing: lower)), marker "
              + "\(String(describing: marker)), unread \(String(describing: unread))"
            try check(counted == expected, "\(place): \(counted), expected \(expected)")
            let capped = try store.timelineCount(
              matching: filter, between: between, newerThan: cursor(marker), unreadRange: range, cap: 2)
            try check(capped == min(expected, 2), "\(place), capped")
          }
        }
      }
    }
    let open = TimelineRange()
    for cap in [0, -1, Int.min] {
      try check(
        try store.timelineCount(matching: filter, between: open, newerThan: nil, unreadRange: nil, cap: cap) == 0,
        "cap \(cap)")
    }
    try check(
      try store.timelineCount(matching: filter, between: open, newerThan: nil, unreadRange: nil, cap: .max) == 13,
      "the largest cap")
    try check(
      try store.timelineCount(
        matching: Filter(authors: [author.publicKey], kinds: [1], limit: 1), between: open, newerThan: nil,
        unreadRange: nil, cap: 100) == 13, "the filter's limit is not used")
  }

  // MARK: Read state

  public static var readStateCaseNames: [String] { readStateCases.map(\.name) }

  public static func runReadState<Store: ReadStateStore>(_ name: String, on store: inout Store) throws {
    guard let entry = readStateCases.first(where: { $0.name == name }) else {
      throw Failure(description: "no case \(name)")
    }
    var erased: any ReadStateStore = store
    try entry.run(&erased)
    if let back = erased as? Store { store = back }
  }

  struct ReadStateCase {
    let name: String
    let run: (inout any ReadStateStore) throws -> Void
  }

  static var readStateCases: [ReadStateCase] {
    [
      ReadStateCase(name: "the read state saves the marker and the unread range together", run: readStateSaved),
      ReadStateCase(name: "the unread range is removed when it ends", run: readStateRangeEnds),
      ReadStateCase(name: "the read state is kept per account and timeline", run: readStateScope),
    ]
  }

  static func syntheticCursor(_ second: Int64, _ byte: UInt8) throws -> TimelineCursor {
    guard let id = EventID(bytes: Array(repeating: byte, count: EventID.byteCount)) else {
      throw Failure(description: "fixture id")
    }
    return TimelineCursor(createdAt: second, id: id)
  }

  static func savedState() throws -> TimelineReadState {
    TimelineReadState(
      marker: try syntheticCursor(900, 1),
      unreadRange: UnreadRange(upper: try syntheticCursor(500, 2), lower: try syntheticCursor(500, 3)))
  }

  static func readStateSaved(_ store: inout any ReadStateStore) throws {
    try check(try store.readState(account: account, timeline: "home") == TimelineReadState(), "nothing saved")
    let state = try savedState()
    try check(state.unreadRange != nil, "fixture")
    try store.saveReadState(state, account: account, timeline: "home")
    try check(try store.readState(account: account, timeline: "home") == state, "saved together")
    let moved = TimelineReadState(
      marker: try syntheticCursor(950, 4),
      unreadRange: UnreadRange(upper: try syntheticCursor(600, 5), lower: try syntheticCursor(400, 6)))
    try store.saveReadState(moved, account: account, timeline: "home")
    try check(try store.readState(account: account, timeline: "home") == moved, "replaced together")
  }

  static func readStateRangeEnds(_ store: inout any ReadStateStore) throws {
    try store.saveReadState(try savedState(), account: account, timeline: "home")
    let markerOnly = TimelineReadState(marker: try syntheticCursor(950, 4))
    try store.saveReadState(markerOnly, account: account, timeline: "home")
    try check(try store.readState(account: account, timeline: "home") == markerOnly, "the range ended")
    try store.saveReadState(try savedState(), account: account, timeline: "home")
    try store.saveReadState(TimelineReadState(), account: account, timeline: "home")
    try check(try store.readState(account: account, timeline: "home") == TimelineReadState(), "all removed")
    try check(
      UnreadRange(upper: try syntheticCursor(500, 2), lower: try syntheticCursor(500, 2)) == nil
        && UnreadRange(upper: try syntheticCursor(400, 2), lower: try syntheticCursor(500, 2)) == nil, "ends that met")
  }

  /// Timeline names compare by their bytes: "café" precomposed and decomposed are two timelines.
  static func readStateScope(_ store: inout any ReadStateStore) throws {
    try store.saveReadState(try savedState(), account: account, timeline: "caf\u{E9}")
    try check(try store.readState(account: otherAccount, timeline: "caf\u{E9}") == TimelineReadState(), "account")
    try check(try store.readState(account: account, timeline: "cafe\u{301}") == TimelineReadState(), "timeline")
    let saved = try savedState()
    try check(try store.readState(account: account, timeline: "caf\u{E9}") == saved, "own")
  }
}
