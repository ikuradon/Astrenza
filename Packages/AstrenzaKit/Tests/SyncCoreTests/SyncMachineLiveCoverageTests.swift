import AstrenzaCore
import NostrKit
import NostrTestSupport
import RelayCore
import StoreCore
import Testing

@testable import SyncCore

/// What a live stream covered is recorded (decision 0002, "Live coverage"): one piece per stretch every chunk was served
/// without interruption, from when the stream went out (above a full backlog) to the live overlap before the last
/// message heard from the relay, cut above an event the store did not write, voided by AUTH. Each test also checks a
/// mutant interval of the rule it protects against what the relay holds and the stream did not bring.
struct SyncMachineLiveCoverageTests {
  typealias Fix = SyncFixtures

  static let start = Fix.now
  static let overlap = SyncConfig().liveOverlap
  static let shape0 = Filter(authors: [Fix.authors[0].publicKey], kinds: SyncConfig().kinds).shape

  /// Author 0 on relay A, open; the resume found nothing, and the stream went out at `start`.
  static func started(
    config: SyncConfig = Fix.config, information: RelayInformation = RelayInformation()
  ) throws -> (SyncDriver, RequestID) {
    var driver = SyncDriver(config: config)
    driver.send(.relayStatus(Fix.relayA, SyncDriver.status(.open, information: information)))
    driver.send(.start(Fix.setup([0: [Fix.relayA]])))
    let live = try #require(driver.machine.relays[Fix.relayA]?.live)
    #expect(driver.machine.relays[Fix.relayA]?.liveSent == start)
    return (driver, live)
  }

  /// Notes by the author created at `times`: the relay holds them, and the stream brings them now (stored unless
  /// `unstored`).
  @discardableResult
  static func deliver(
    _ driver: inout SyncDriver, _ live: RequestID, _ times: [Int64], author: Int = 0, unstored: Bool = false
  ) -> [Event] {
    let events = posted(&driver, times, author: author)
    if !unstored { driver.stored.formUnion(events.map(\.id)) }
    driver.send(.events(Fix.relayA, live, events, unstored: unstored ? events.map(\.id) : []))
    return events
  }

  /// Notes the relay holds that never reached the stream.
  @discardableResult
  static func posted(_ driver: inout SyncDriver, _ times: [Int64], author: Int = 0) -> [Event] {
    let events = times.map { Fix.authors[author].sign(createdAt: $0, kind: 1, content: "live note \(author)-\($0)") }
    driver.relayEvents[Fix.relayA, default: []] += events
    return events
  }

  /// The intervals recorded after command `mark`.
  static func recorded(_ driver: SyncDriver, after mark: Int) -> [CoverageInterval] {
    driver.commands.dropFirst(mark).compactMap { if case .recordCompleted(let interval) = $0 { interval } else { nil } }
  }

  /// Notes of the relay inside an interval, by an author its shape names, that the store does not hold: what coverage
  /// must never claim.
  static func unsound(_ intervals: [CoverageInterval], _ driver: SyncDriver) -> [Event] {
    intervals.flatMap { interval in
      (driver.relayEvents[interval.relay] ?? []).filter { event in
        (interval.shape.authors ?? []).contains(event.pubkey)
          && (interval.since...interval.until).contains(event.createdAt) && !driver.stored.contains(event.id)
      }
    }
  }

  static func interval(_ range: ClosedRange<Int64>, shape: FilterShape = shape0) -> CoverageInterval {
    CoverageInterval(relay: Fix.relayA, shape: shape, since: range.lowerBound, until: range.upperBound)
  }

  // MARK: - Clean spans

  /// An hour of live reading, the last message a pong, then the app leaves: the stream's span is recorded up to the
  /// overlap before that pong, and the next resume starts there.
  @Test func aServedStreamRecordsItsSpanWhenTheAppLeaves() throws {
    var (driver, live) = try Self.started()
    driver.send(.streamServed(Fix.relayA, live))
    driver.unix = Self.start + 600
    Self.deliver(&driver, live, [Self.start + 590])
    driver.unix = Self.start + 3600
    driver.send(.heard(Fix.relayA))
    driver.unix += 30
    let mark = driver.commands.count
    driver.send(.background)
    let piece = Self.interval(Self.start...(Self.start + 3600 - Self.overlap))
    #expect(Self.recorded(driver, after: mark) == [piece])
    #expect(driver.commands.dropFirst(mark).contains(.recordFilterShape(Fix.relayA, Self.shape0)))
    #expect(driver.machine.coverage.covered(Fix.authors[0].publicKey, on: Fix.relayA).last?.upperBound == piece.until)
    #expect(Self.unsound([piece], driver).isEmpty)
  }

  /// The recorded shape reads back from the store at the next launch, and that launch's resume pages only from where the
  /// stream ended.
  @Test func theRecordedPieceReadsBackAtTheNextLaunch() throws {
    var (driver, live) = try Self.started()
    driver.send(.streamServed(Fix.relayA, live))
    driver.unix = Self.start + 3600
    driver.send(.heard(Fix.relayA))
    driver.send(.background)
    var store = InMemoryStore()
    for command in driver.commands {
      switch command {
      case .recordFilterShape(let relay, let shape):
        store.recordFilterShape(shape, relay: relay, account: Fix.account)
      case .recordCompleted(let interval): store.recordCompleted(interval, account: Fix.account)
      default: continue
      }
    }
    let loaded = try CoverageSnapshot.load(
      from: store, account: Fix.account, relays: [Fix.relayA], kinds: SyncConfig().kinds)
    let end = Self.start + 3600 - Self.overlap
    #expect(loaded.covered(Fix.authors[0].publicKey, on: Fix.relayA).last?.upperBound == end)
    var relaunch = SyncDriver()
    relaunch.autoAnswer = false
    relaunch.unix = Self.start + 3 * 3600
    relaunch.send(.relayStatus(Fix.relayA, SyncDriver.status(.open)))
    relaunch.send(.start(Fix.setup([0: [Fix.relayA]], coverage: loaded)))
    #expect(relaunch.machine.ranges.values.map(\.since) == [end + 1])
  }

  // MARK: - Where a piece ends

  /// The socket dies silently after the last message; the drop is seen two minutes later. The piece ends at the last
  /// message heard, never at the moment the drop was seen: a note posted in between never reached the stream.
  @Test func aDropRecordsOnlyUpToTheLastMessageHeardBeforeIt() throws {
    var (driver, live) = try Self.started()
    driver.send(.streamServed(Fix.relayA, live))
    driver.unix = Self.start + 600
    Self.deliver(&driver, live, [Self.start + 595])
    Self.posted(&driver, [Self.start + 650])
    driver.unix = Self.start + 735
    let mark = driver.commands.count
    driver.send(.relayStatus(Fix.relayA, SyncDriver.status(.waiting)))
    let piece = Self.interval(Self.start...(Self.start + 600 - Self.overlap))
    #expect(Self.recorded(driver, after: mark) == [piece])
    #expect(driver.machine.heard[Fix.relayA] == nil, "nothing heard on the dead socket counts for the next one")
    #expect(Self.unsound([piece], driver).isEmpty)
    let acrossDrop = Self.interval(Self.start...(Self.start + 735 - Self.overlap))
    #expect(!Self.unsound([acrossDrop], driver).isEmpty, "a span recorded across the drop")
  }

  /// The socket died silently and the app leaves before the ping noticed: nothing past the last message is claimed.
  @Test func aBackgroundClaimsNothingPastTheLastMessageHeard() throws {
    var (driver, live) = try Self.started()
    driver.send(.streamServed(Fix.relayA, live))
    driver.unix = Self.start + 600
    Self.deliver(&driver, live, [Self.start + 600])
    Self.posted(&driver, [Self.start + 1000])
    driver.unix = Self.start + 1100
    let mark = driver.commands.count
    driver.send(.background)
    let piece = Self.interval(Self.start...(Self.start + 600 - Self.overlap))
    #expect(Self.recorded(driver, after: mark) == [piece])
    #expect(Self.unsound([piece], driver).isEmpty)
    let pastHeard = Self.interval(Self.start...(Self.start + 1100 - Self.overlap))
    #expect(!Self.unsound([pastHeard], driver).isEmpty, "a span claimed beyond the last message heard")
  }

  /// A live note the store did not write ends the piece below it, and nothing above it is recorded: the next resume
  /// starts below the note and fetches it again.
  @Test func anUnstoredLiveEventEndsThePieceBelowIt() throws {
    var (driver, live) = try Self.started()
    driver.send(.streamServed(Fix.relayA, live))
    driver.unix = Self.start + 300
    Self.deliver(&driver, live, [Self.start + 300])
    driver.unix = Self.start + 500
    let mark = driver.commands.count
    Self.deliver(&driver, live, [Self.start + 420], unstored: true)
    let piece = Self.interval(Self.start...(Self.start + 419))
    #expect(Self.recorded(driver, after: mark) == [piece])
    driver.unix = Self.start + 800
    Self.deliver(&driver, live, [Self.start + 790])
    driver.send(.background)
    #expect(Self.recorded(driver, after: mark) == [piece], "nothing above the note")
    #expect(Self.unsound([piece], driver).isEmpty)
    #expect(driver.reports.contains { if case .liveUnstored = $0 { true } else { false } })
    let overFailure = Self.interval(Self.start...(Self.start + 500 - Self.overlap))
    #expect(!Self.unsound([overFailure], driver).isEmpty, "a span recorded over a store failure")
    #expect(Self.resumeStart(&driver) == piece.until + 1)
  }

  /// A note the store did not write that reached the machine through another request of the relay (one whose range
  /// already ended) ends the stream's piece below it too: the piece never covers a failed write, whoever brought it.
  @Test func aFailedWriteOfAnotherRequestEndsThePieceBelowIt() throws {
    var (driver, live) = try Self.started()
    driver.send(.streamServed(Fix.relayA, live))
    driver.unix = Self.start + 600
    Self.deliver(&driver, live, [Self.start + 600])
    let failed = Self.posted(&driver, [Self.start + 420])
    let ended = RequestID("an ended page")
    driver.send(.events(Fix.relayA, ended, failed, unstored: failed.map(\.id)))
    let mark = driver.commands.count
    driver.send(.background)
    let piece = Self.interval(Self.start...(Self.start + 419))
    #expect(Self.recorded(driver, after: mark) == [piece])
    #expect(Self.unsound(Self.recorded(driver, after: mark), driver).isEmpty)
  }

  /// A backlog note the store did not write, before the stream was served: the piece would start above it, over a
  /// second no page covered, so nothing is recorded and the next resume fetches the note again.
  @Test func anUnstoredBacklogEventLeavesThePieceUnrecorded() throws {
    var (driver, live) = try Self.started()
    driver.unix = Self.start + 2
    Self.deliver(&driver, live, [Self.start + 1], unstored: true)
    driver.send(.streamServed(Fix.relayA, live))
    driver.unix = Self.start + 600
    driver.send(.heard(Fix.relayA))
    let mark = driver.commands.count
    driver.send(.background)
    #expect(Self.recorded(driver, after: mark).isEmpty)
    #expect(Self.resumeStart(&driver) == Self.start + 1)
  }

  /// Back in the foreground with every page held: where the relay's resume starts.
  static func resumeStart(_ driver: inout SyncDriver) -> Int64? {
    driver.autoAnswer = false
    driver.unix += 600
    driver.send(.foreground)
    return driver.machine.ranges.values.filter { $0.relay == Fix.relayA && $0.purpose == .resume }.map(\.since).min()
  }

  // MARK: - Where a piece starts

  /// A slow relay answers the backlog full (the page limit, 5) with notes posted after the stream went out: the piece
  /// would start above the oldest of them, not when the stream went out, since the two oldest notes were cut. No page
  /// covered the seconds between, so nothing is recorded and the next resume pages them.
  @Test func aFullBacklogAboveTheSendLeavesThePieceUnrecorded() throws {
    var (driver, live) = try Self.started()
    driver.unix = Self.start + 10
    Self.posted(&driver, [Self.start + 1, Self.start + 2])
    Self.deliver(&driver, live, (3...7).map { Self.start + $0 }.reversed())
    driver.send(.streamServed(Fix.relayA, live))
    #expect(driver.machine.relays[Fix.relayA]?.pieceStart == Self.start + 4)
    driver.unix = Self.start + 2000
    driver.send(.heard(Fix.relayA))
    let mark = driver.commands.count
    driver.send(.background)
    #expect(Self.recorded(driver, after: mark).isEmpty)
    let fromSent = Self.interval(Self.start...(Self.start + 2000 - Self.overlap))
    #expect(!Self.unsound([fromSent], driver).isEmpty, "a span from the send below a full backlog")
    #expect(Self.resumeStart(&driver) == Self.start + 1)
  }

  /// A backlog under the limit starts the piece when the stream went out; the relay's `max_limit` lowers the limit, so
  /// three notes fill it, the piece would start above the oldest of them, and nothing is recorded.
  @Test(arguments: [(nil, 4), (3, 3)] as [(Int?, Int)])
  func theBacklogIsFullAtTheRelaysLimit(maxLimit: Int?, count: Int) throws {
    var (driver, live) = try Self.started(information: RelayInformation(maxLimit: maxLimit))
    driver.unix = Self.start + 10
    Self.deliver(&driver, live, (0..<count).map { Self.start + 10 - Int64($0) * 3 })
    driver.send(.streamServed(Fix.relayA, live))
    #expect(driver.machine.relays[Fix.relayA]?.pieceStart == (maxLimit == nil ? Self.start : Self.start + 5))
    driver.unix = Self.start + 600
    driver.send(.heard(Fix.relayA))
    let mark = driver.commands.count
    driver.send(.background)
    #expect(Self.recorded(driver, after: mark).map(\.since) == (maxLimit == nil ? [Self.start] : []))
  }

  /// A signed `created_at` can be the largest number there is, and a stream has no end: a relay that sends one post at a
  /// time fills its backlog with that one. No second is above it, so nothing is recorded.
  @Test(arguments: [false, true])
  func aPostDatedAtTheLastSecondStartsNoPiece(unstored: Bool) throws {
    var (driver, live) = try Self.started(information: RelayInformation(maxLimit: 1))
    Self.deliver(&driver, live, [.max], unstored: unstored)
    driver.send(.streamServed(Fix.relayA, live))
    driver.unix = Self.start + 600
    driver.send(.heard(Fix.relayA))
    let mark = driver.commands.count
    driver.send(.background)
    #expect(Self.recorded(driver, after: mark).isEmpty)
  }

  /// A stream never served (a chunk that never answered) records nothing, however long it ran.
  @Test func aStreamNeverServedRecordsNothing() throws {
    var (driver, live) = try Self.started()
    driver.unix = Self.start + 300
    Self.deliver(&driver, live, [Self.start + 300])
    Self.posted(&driver, [Self.start + 500])
    driver.unix = Self.start + 1000
    driver.send(.heard(Fix.relayA))
    let mark = driver.commands.count
    driver.send(.background)
    #expect(Self.recorded(driver, after: mark).isEmpty)
    let unserved = Self.interval(Self.start...(Self.start + 1000 - Self.overlap))
    #expect(!Self.unsound([unserved], driver).isEmpty, "a span counted before every chunk was served")
  }

  /// A served report for a stream the machine already replaced counts for nothing.
  @Test func aServedReportOfAReplacedStreamIsIgnored() throws {
    var (driver, old) = try Self.started()
    driver.unix = Self.start + 100
    driver.send(.resume)
    #expect(driver.machine.relays[Fix.relayA]?.live != old)
    driver.send(.streamServed(Fix.relayA, old))
    driver.unix = Self.start + 600
    driver.send(.heard(Fix.relayA))
    let mark = driver.commands.count
    driver.send(.background)
    #expect(Self.recorded(driver, after: mark).isEmpty)
  }
}
