import AstrenzaCore
import FakeRelay
import NostrKit
import NostrTestSupport
import RelayCore
import RelayWorld
import SyncCore

/// Twenty relays with a few people each, as many as the app reads on Wi-Fi: the first four, which are asked first, have
/// the most.
enum Commute {
  static let relays = (0..<20).map { RelayURL("wss://" + "line-\($0 < 10 ? "0" : "")\($0).example") }
  static let people: [(relay: Int, author: TestSigner)] = (0..<28).map { index in
    (index < 20 ? index : index % 4, TestSigner(label: "commute-author-\(index)"))
  }
  static let notes = people.map { _, author in
    (0..<12).map { step in
      author.sign(createdAt: World.epoch - 60 - Int64(step) * 200, kind: 1, content: "seen from the train \(step)")
    }
  }

  static func world(seed: UInt64, configure: (Int, inout WorldRelaySetup) -> Void = { _, _ in }) -> World {
    let setups = relays.indices.map { index in
      let held = people.indices.filter { people[$0].relay == index }.flatMap { notes[$0] }
      var setup = WorldRelaySetup(
        config: FakeRelayConfig(url: relays[index]), events: held, policy: .lazy, auth: SyncPool.readOnly)
      configure(index, &setup)
      return setup
    }
    var world = World(seed: seed, relays: setups, signer: nil)
    world.stepLimit = 2_000_000
    world.broadcast(.foreground)
    return world
  }

  static var setup: SyncSetup {
    let routes = people.map { person in
      let key = person.author.publicKey
      return (key, AuthorRoute(author: key, relays: [relays[person.relay]], source: .relayList))
    }
    return SyncSetup(
      account: World.account, follows: people.map(\.author.publicKey), routes: Dictionary(uniqueKeysWithValues: routes),
      coverage: CoverageSnapshot(kinds: SyncPool.config.kinds))
  }

  static func opens(_ world: World, _ relay: RelayURL) -> Int {
    world.records.log.count { $0.hasSuffix(" \(relay.string) opened") }
  }

  /// When each relay's newest page came, for the first time after `start`.
  static func answered(_ world: World, after start: Instant) -> [RelayURL: Interval] {
    var times: [RelayURL: Interval] = [:]
    for line in world.records.log where line.contains(" sync resumed ") && line.hasSuffix(" complete") {
      let parts = line.split(separator: " ")
      guard let time = Int64(parts[0].dropFirst(2)), time >= start.milliseconds else { continue }
      let relay = RelayURL(String(parts[3]))
      times[relay] = min(times[relay] ?? .milliseconds(.max), .milliseconds(time - start.milliseconds))
    }
    return times
  }
}
