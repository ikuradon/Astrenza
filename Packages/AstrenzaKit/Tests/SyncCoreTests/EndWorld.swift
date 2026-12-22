import AstrenzaCore
import NostrKit
import NostrTestSupport
import RelayCore
import StoreCore

@testable import SyncCore

/// The end of the home timeline over a sync machine (decision 0002, "End slices"): an `EndLoader` asks slices of a
/// `SyncDriver` whose relays answer from fixed events, and time is an input (`advance`). The authors' window is
/// covered, so the start pages nothing, and the lowest post shown is at `lowest`, three hours below the window.
struct EndWorld {
  typealias Fix = SyncFixtures
  typealias Covered = SyncMachineLongAbsenceTests.Covered

  /// The second of the lowest post shown: the first slice's upper end.
  static let lowest = Fix.now - 4 * 3600

  var driver: SyncDriver
  var loader = EndLoader()
  var lowest = EndWorld.lowest
  /// The requests asked and the results, in order.
  var requests: [EndSliceRequest] = []
  var results: [EndSliceResult] = []

  /// The authors on their relays, open (with `information`), the path known not to be metered, the backfill off unless
  /// `backfill`; the relays answer the start's pages unless `answers` is off.
  init(
    _ table: [Int: [RelayURL]], covered: [Covered] = [], information: RelayInformation = RelayInformation(),
    config: SyncConfig = Fix.config, backfill: Bool = false, answers: Bool = true, mutant: EndSliceMutant? = nil,
    fillMutant: GapFillMutant? = nil
  ) {
    var config = config
    if !backfill { config.backfillPosts = 0 }
    driver = SyncDriver(config: config)
    driver.autoAnswer = answers
    driver.machine.endMutant = mutant
    driver.machine.fillMutant = fillMutant
    loader.mutant = mutant
    let relays = Set(table.values.flatMap { $0 }).sorted()
    for relay in relays { driver.send(.relayStatus(relay, SyncDriver.status(.open, information: information))) }
    driver.send(.meteredPath(false))
    var entries = covered
    for (author, relays) in table.sorted(by: { $0.key < $1.key }) {
      for relay in relays { entries.append(.init(author, relay, (Fix.now - 3600)...Fix.now)) }
    }
    driver.send(.start(Fix.setup(table, coverage: SyncMachineLongAbsenceTests.coverage(entries))))
  }

  /// The relay closes every request from now on with `reason`.
  mutating func fail(_ relay: RelayURL, _ reason: String = "error: down") {
    driver.failAfter[relay] = (fetches: driver.answered[relay, default: 0], end: .closed(RelayReason(reason)))
  }

  mutating func heal(_ relay: RelayURL) {
    driver.failAfter[relay] = nil
  }

  mutating func advance(_ seconds: Int64) {
    let later = driver.now + .seconds(seconds)
    driver.now = later
    driver.unix += seconds
  }

  /// Asks the loader's next slice of the machine (the relays answer at once while `autoAnswer` is on); returns the
  /// result once the slice ended and the loader took it, nil while it runs or when the loader has nothing left to ask.
  @discardableResult
  mutating func step(tapped: Bool = false, hundredth: Int64? = nil) -> EndSliceResult? {
    guard let request = loader.nextSlice(lowest: lowest, hundredth: hundredth, tapped: tapped) else { return nil }
    requests.append(request)
    let number = driver.machine.endSlices.count + 1
    driver.send(.loadOlder(request))
    return take(number)
  }

  /// Gives the loader the result of slice `number` once it ended, settled as the shell settles it, with the posts the
  /// "store" holds in it below the lowest post shown; the machine then lets the result go, as after the shell took it.
  mutating func take(_ number: Int) -> EndSliceResult? {
    guard let ended = driver.machine.endSlices.results[number] else { return nil }
    var result = driver.machine.settled(ended)
    driver.send(.endSliceTaken(number))
    result.posts = posts(in: result.slice)
    loader.ended(result, posts: result.posts)
    results.append(result)
    return result
  }

  /// The notes and reposts the answers stored inside the seconds, below the lowest post shown (all of its second's
  /// posts are shown).
  func posts(in seconds: ClosedRange<Int64>) -> Int {
    let events = driver.relayEvents.values.flatMap { $0 }
    return Set(
      events.filter {
        driver.stored.contains($0.id) && $0.kind != 5 && seconds.contains($0.createdAt) && $0.createdAt < lowest
      }.map(\.id)
    ).count
  }

  /// The fetches sent to `relay` after the first `count` commands.
  func fetches(to relay: RelayURL, after count: Int = 0) -> [Filter] {
    driver.commands[count...].flatMap { command -> [Filter] in
      if case .submit(relay, let spec) = command, spec.mode == .fetch { spec.filters } else { [] }
    }
  }

  /// Every fetch sent after the first `count` commands, with its relay.
  func fetches(after count: Int = 0) -> [(RelayURL, Filter)] {
    driver.commands[count...].flatMap { command -> [(RelayURL, Filter)] in
      if case .submit(let relay, let spec) = command, spec.mode == .fetch {
        spec.filters.map { (relay, $0) }
      } else {
        []
      }
    }
  }

  var rows: [ClosedRange<Int64>] { driver.machine.homeGaps(unixNow: driver.unix).rows }

  func missing(_ author: Int) -> [ClosedRange<Int64>] {
    driver.machine.homeGaps(unixNow: driver.unix).missing[Fix.authors[author].publicKey] ?? []
  }

  /// `count` notes by the author, one every `step` seconds down from `newest`.
  static func notes(_ author: Int, count: Int, newest: Int64 = lowest - 5, step: Int64) -> [Event] {
    Fix.notes(author, count: count, newest: newest, step: step)
  }
}

extension EndLoader {
  struct NothingLeftToAsk: Error {}

  /// The next slice; a test that expects one fails when the loader has nothing left to ask.
  mutating func askNext(lowest: Int64, hundredth: Int64? = nil, tapped: Bool = false) throws -> EndSliceRequest {
    guard let request = nextSlice(lowest: lowest, hundredth: hundredth, tapped: tapped) else {
      throw NothingLeftToAsk()
    }
    return request
  }
}
