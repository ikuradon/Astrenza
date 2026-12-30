import AstrenzaCore
import FakeRelay
import Foundation
import NostrKit
import NostrTestSupport
import RelayCore
import RelayPoolTestSupport
import StoreCore
import SyncCore
import Testing

@testable import Sync

/// What a second timeline asks of the relays beside Home (docs/spec.md, "Timelines"), counted on fake ones: the account
/// and the person follow 500 people each, 150 of them the same, who write to two or three of 40 relays, the first ones
/// the most.
@Suite(.serialized, .hangCap)
struct SyncShellSideCostTests {
  typealias Fix = SyncFixtures
  typealias World = SideWorld

  struct Cost: Equatable, CustomStringConvertible {
    var sockets = 0
    var requests = 0
    var streams = 0
    var streamRelays = 0

    var description: String {
      "\(sockets) sockets opened, \(requests) requests, \(streams) streams on \(streamRelays) relays"
    }
  }

  static let writers = (0..<40).map { RelayURL("wss://\($0).writers.example.com") }

  static func world(mobileData: Bool) throws -> SyncTestBed {
    var settings = Fix.settings
    settings.mobileData = mobileData
    let relays = [Fix.bootA, Fix.bootB, Fix.own].map { Fix.relay($0, $0 == Fix.bootA ? events.lists : []) }
    return try SyncTestBed(
      account: Fix.account.publicKey, settings: settings,
      relays: relays + writers.map { Fix.relay($0, events.notes[$0] ?? []) }, adjust: { _ in })
  }

  static let events: (lists: [Event], notes: [RelayURL: [Event]]) = {
    let people = (0..<850).map { TestSigner(label: "side-cost-\($0)") }
    let follows = { (list: ArraySlice<TestSigner>) -> [NostrKit.Tag] in list.map { ["p", $0.publicKey.hex] } }
    var generator = SeededRandom(seed: 7)
    var lists = [
      Fix.account.sign(createdAt: Fix.now - 5000, kind: 3, tags: follows(people[..<500]), content: ""),
      Fix.account.sign(createdAt: Fix.now - 5000, kind: 10_002, tags: [["r", Fix.own.string]], content: ""),
      World.person.sign(createdAt: Fix.now - 5000, kind: 3, tags: follows(people[350...]), content: ""),
    ]
    var notes: [RelayURL: [Event]] = [:]
    for person in people {
      var relays: Set<RelayURL> = []
      let count = Int.random(in: 2...3, using: &generator)
      while relays.count < count {
        let place = Double.random(in: 0..<1, using: &generator)
        relays.insert(writers[Int(place * place * Double(writers.count))])
      }
      lists.append(Fix.relayList(person, write: relays.sorted()))
      let time = Fix.now - Int64.random(in: 1...80_000, using: &generator)
      let note = person.sign(createdAt: time, kind: 1, content: "")
      for relay in relays { notes[relay, default: []].append(note) }
    }
    return (lists, notes)
  }()

  /// What was opened and asked since `start`, and what streams beside Home's.
  static func cost(_ bed: SyncTestBed, since start: Int) async -> Cost {
    var cost = Cost()
    for action in bed.transport.actions.dropFirst(start) {
      switch action {
      case .open: cost.sockets += 1
      case .send(_, let text) where text.hasPrefix(#"["REQ""#): cost.requests += 1
      default: continue
      }
    }
    let streams = await bed.sync.side?.requests ?? [:]
    cost.streams = streams.count
    cost.streamRelays = Set(streams.values).count
    return cost
  }

  /// Opened the first time it asks for 500 relay lists too. Closed, it asks nothing; opened again, for the posts alone.
  @Test(arguments: [false, true])
  func aSecondTimelineOfFiveHundredPeopleCosts(mobileData: Bool) async throws {
    let bed = try Self.world(mobileData: mobileData)
    await bed.discoverAndStart()
    var start = bed.transport.actions.count
    let timeline = await bed.open(.home(of: World.person.publicKey))
    let first = await Self.cost(bed, since: start)
    await timeline.close()
    await bed.settle()
    start = bed.transport.actions.count
    await bed.advance(by: .minutes(10))
    #expect(await Self.cost(bed, since: start) == Cost())
    start = bed.transport.actions.count
    let reopened = await bed.open(.home(of: World.person.publicKey))
    let again = await Self.cost(bed, since: start)
    #expect(await reopened.authors()?.count == 501)

    // Everybody has two of the forty relays, most of which Home reads anyway.
    let (home, side) = (await bed.state.plan?.relays ?? [], await bed.side.plan?.relays ?? [])
    #expect(Set(home).union(side).count <= 60)
    #expect(first.streams == side.count && first.streamRelays == side.count, "\(first)")
    #expect(first.requests <= 200 && again.requests <= 130, "\(first) \(again)")
    #expect(first.sockets <= 5 && again.sockets <= first.sockets, "\(first) \(again)")
  }
}
