import AstrenzaCore
import FakeRelay
import NostrKit
import NostrTestSupport
import RelayCore
import RelayWorld
import StoreCore
import Testing

#if canImport(Store)
  import Store
#endif

/// The store a world writes (decision 0002, harness rules): the in-memory store on every platform, and on macOS also
/// the GRDB store on an in-memory database. Scenarios that read the store run against each.
enum WorldStore: String, Sendable, CustomTestStringConvertible {
  case memory
  #if canImport(Store)
    case grdb
  #endif

  static var all: [WorldStore] {
    #if canImport(Store)
      [.memory, .grdb]
    #else
      [.memory]
    #endif
  }

  /// A new, empty store.
  func make() throws -> any SyncStore {
    switch self {
    case .memory: InMemoryStore()
    #if canImport(Store)
      case .grdb: try GRDBStore()
    #endif
    }
  }

  var testDescription: String { rawValue }
}

/// Synthetic, signed history shared by the scenarios (R12): four throwaway authors, notes spread over an hour with
/// clusters of several notes in one second. Signed once; each seed picks from it.
enum Pool {
  static let authors = (0..<4).map { TestSigner(label: "world-author-\($0)") }
  static let notes: [Event] = {
    var events: [Event] = []
    for (index, author) in authors.enumerated() {
      for step in 0..<30 {
        let second = World.epoch + 3600 - Int64(step * 97 + index * 13)
        events.append(author.sign(createdAt: second, kind: 1, content: "synthetic note \(index)-\(step)"))
      }
      // A cluster: five notes in one second.
      for copy in 0..<5 {
        events.append(
          author.sign(createdAt: World.epoch + 1800 + Int64(index), kind: 1, content: "cluster \(index)-\(copy)"))
      }
    }
    return events
  }()

  static var newest: Int64 { notes.map(\.createdAt).max() ?? World.epoch }
  static let notesFilter = Filter(authors: authors.map(\.publicKey), kinds: [1])
  static let seeds: [UInt64] = Array(1...20)

  static let urls = [
    "wss://relay-a.example", "wss://relay-b.example", "wss://relay-c.example", "wss://relay-d.example",
    "wss://relay-e.example",
  ].map(RelayURL.init)

  static func url(_ index: Int) -> RelayURL { urls[index] }

  /// A seeded subset of the pool.
  static func subset(_ random: inout SeededRandom, share: Int64 = 70) -> [Event] {
    notes.filter { _ in random.int64(in: 0...99) < share }
  }

  static func filter(_ random: inout SeededRandom) -> Filter {
    let count = Int(random.int64(in: 1...Int64(authors.count)))
    let start = Int(random.int64(in: 0...Int64(authors.count - count)))
    return Filter(
      authors: authors[start..<(start + count)].map(\.publicKey), kinds: [1], limit: Int(random.int64(in: 2...20)))
  }
}

/// A mixed workload: fetches, streams (cancelled again later, as a caller would) and optionally COUNTs at seeded times,
/// with relay drops and new events. All streams are cancelled at the end, so every request ends.
struct Workload {
  var counts = false
  var drops = true
  var steps = 40

  func run(_ world: inout World, seed: UInt64) {
    var random = SeededRandom(seed: seed &* 7919)
    let relays = world.relays
    var spare = Pool.notes.filter { event in !relays.contains { world.fakes[$0]?.events.contains(event) ?? false } }
    var live: [RelayURL: [RequestID]] = [:]
    for _ in 0..<steps {
      world.run(for: .milliseconds(random.int64(in: 100...3000)))
      let relay = relays[Int(random.int64(in: 0...Int64(relays.count - 1)))]
      switch random.int64(in: 0...99) {
      case 0..<55:
        fetch(&world, relay: relay, &random)
      case 55..<68:
        let id = world.nextRequestID("live")
        live[relay, default: []].append(id)
        world.submit(RequestSpec(id: id, mode: .stream, filters: [Pool.filter(&random)]), to: relay)
      case 68..<75:
        if let oldest = live[relay]?.first {
          live[relay]?.removeFirst()
          world.input(.cancel(oldest), to: relay)
        }
      case 75..<85 where counts:
        world.submit(
          RequestSpec(id: world.nextRequestID("count"), mode: .fetch, operation: .count, filters: [Pool.notesFilter]),
          to: relay)
      case 85..<92 where drops:
        world.relayDrops(relay)
      default:
        publish(&world, relay: relay, &spare)
      }
    }
    world.run(for: .minutes(2))
    for relay in relays {
      for id in live[relay] ?? [] { world.input(.cancel(id), to: relay) }
    }
    world.run(for: .minutes(3))
  }

  private func fetch(_ world: inout World, relay: RelayURL, _ random: inout SeededRandom) {
    world.submit(
      RequestSpec(id: world.nextRequestID("fetch"), mode: .fetch, filters: [Pool.filter(&random)]), to: relay)
  }

  private func publish(_ world: inout World, relay: RelayURL, _ spare: inout [Event]) {
    if !spare.isEmpty { world.relayPublishes(spare.removeFirst(), on: relay) }
  }
}

extension World {
  /// Every events the fake relay holds that match the interval's shape and time range.
  func relayHolds(_ interval: CoverageInterval) -> [Event] {
    var filter = interval.shape.filter
    filter.since = interval.since
    filter.until = interval.until
    return fakes[interval.relay]?.events.filter(filter.matches) ?? []
  }

  /// REQs sent per subscription id, one dictionary per connection (split at each `opened`).
  func reqsPerConnection(_ relay: RelayURL) -> [[String: Int]] {
    var connections: [[String: Int]] = [[:]]
    let opened = " \(relay.string) opened"
    let sent = " \(relay.string) > [\"REQ\",\""
    for line in records.log {
      if line.hasSuffix(opened) {
        connections.append([:])
      } else if let range = line.range(of: sent) {
        let id = line[range.upperBound...].prefix { $0 != "\"" }
        connections[connections.count - 1][String(id), default: 0] += 1
      }
    }
    return connections
  }

  /// Requests whose REQ the relay closed with `auth-required`.
  func refusedForAuth(_ relay: RelayURL) -> Set<RequestID> {
    let prefix = "[\"CLOSED\",\""
    var refused: Set<RequestID> = []
    for line in wire(relay, "<") where line.hasPrefix(prefix) && line.contains("auth-required") {
      let id = line.dropFirst(prefix.count).prefix { $0 != "\"" }
      refused.formUnion(records.subscriptionOwners["\(relay.string) \(id)"] ?? [])
    }
    return refused
  }

  /// Wire log lines for one relay, client to relay (`>`) or relay to client (`<`).
  func wire(_ relay: RelayURL, _ direction: String) -> [String] {
    let marker = " \(relay.string) \(direction) "
    return records.log.compactMap { line in
      line.range(of: marker).map { String(line[$0.upperBound...]) }
    }
  }
}
