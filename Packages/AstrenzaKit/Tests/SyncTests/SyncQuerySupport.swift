import AstrenzaCore
import FakeRelay
import Foundation
import NostrKit
import NostrTestSupport
import RelayCore
import RelayPool
import RelayPoolTestSupport
import Store
import StoreCore
import SyncCore
import Synchronization
import Testing

@testable import Sync

/// Reads a query stream in its own task, keeping every update.
final class QueryReader: Sendable {
  private let received = Mutex<[QueryUpdate]>([])
  private let over = Mutex(false)
  private let task = Mutex<Task<Void, Never>?>(nil)

  init(_ stream: AsyncStream<QueryUpdate>) {
    let reading = Task { [weak self] in
      for await update in stream { self?.received.withLock { $0.append(update) } }
      self?.over.withLock { $0 = true }
    }
    task.withLock { $0 = reading }
  }

  var updates: [QueryUpdate] { received.withLock { $0 } }

  /// The stream finished (or the reader was cancelled).
  var finished: Bool { over.withLock { $0 } }

  var end: QueryEnd? {
    updates.lazy.compactMap { update -> QueryEnd? in if case .ended(let end) = update { end } else { nil } }.first
  }

  var local: [Event]? {
    if case .local(let events) = updates.first { events } else { nil }
  }

  /// The events of `.stored` updates, in order.
  var stored: [Event] {
    updates.flatMap { update -> [Event] in if case .stored(let events) = update { events } else { [] } }
  }

  /// The events of `.stored` updates before the end.
  var storedBeforeEnd: [Event] {
    updates.prefix { if case .ended = $0 { false } else { true } }.flatMap { update -> [Event] in
      if case .stored(let events) = update { events } else { [] }
    }
  }

  /// Stops reading: the stream terminates.
  func cancel() {
    task.withLock { $0?.cancel() }
  }
}

/// The query worlds of the shell tests (synthetic keys, example hosts).
enum QueryWorld {
  typealias Fix = SyncFixtures

  static let hour: Int64 = 3600

  /// Author 0's notes and deletions (the home kinds) over the last six hours.
  static func spec(_ author: TestSigner = Fix.authors[0], since: Int64 = Fix.now - 6 * hour) -> QuerySpec {
    QuerySpec(authors: [author.publicKey], kinds: SyncConfig().kinds, since: since)
  }

  /// The shell world after discovery, before the home sync starts: author 0's kind 10002 (relay A) is stored, and relay
  /// A holds three of its notes.
  static func discovered(
    configure: [RelayURL: (inout FakeRelayConfig) -> Void] = [:], settings: SyncSettings = Fix.settings,
    store: GRDBStore? = nil
  ) async throws -> SyncTestBed {
    let bed = try SyncWorld.make(
      notes: [0: Fix.notes(Fix.authors[0], count: 3)], configure: configure, settings: settings, store: store)
    await bed.sync.discover()
    await bed.settle()
    return bed
  }

  /// One follow (author 0, relays A and B) and the own relay planned in three sockets of `socketCap`; author 1 writes
  /// to relay C (its kind 10002 stored), which holds two of its notes and is no relay of the home plan.
  static func besideHome(socketCap: Int, start: Bool = true, silentC: Bool = false) async throws -> SyncTestBed {
    let bed = try SyncWorld.twoRelays(budget: 3) { $0.socketCap = socketCap }
    bed.network.add(
      Fix.relay(Fix.relayC, Fix.notes(Fix.authors[1], count: 2)) { $0.neverAnswer = silentC })
    try await storeList(Fix.relayList(Fix.authors[1], write: [Fix.relayC]), in: bed)
    await bed.sync.discover()
    await bed.settle()
    if start {
      await bed.sync.startHome()
      await bed.settle()
    }
    return bed
  }

  static func storeList(_ list: Event, in bed: SyncTestBed) async throws {
    let verified = try #require(VerifiedEvent(verifying: list))
    await bed.sync.writer.storeForTest([verified], from: Fix.bootA)
  }

  /// Starts a query and reads its stream.
  static func read(_ spec: QuerySpec, in bed: SyncTestBed) async -> QueryReader {
    QueryReader(await bed.sync.query(spec))
  }

  /// Settles until the reader has the query's end.
  @discardableResult static func ended(_ reader: QueryReader, in bed: SyncTestBed) async -> QueryEnd? {
    await bed.settle()
    _ = await spin(until: { reader.end != nil }, "the query did not end")
    return reader.end
  }

  /// The relays each request of a query with this floor went to, in order (the pool numbers subscriptions its own way:
  /// a query's REQ is the one whose filter starts at the query's `since`).
  static func queryRequests(_ bed: SyncTestBed, since: Int64 = spec().since) -> [RelayURL] {
    requests(bed, since: since).map(\.relay)
  }

  /// The relays a request of a query with this floor was closed on.
  static func queryCloses(_ bed: SyncTestBed, since: Int64 = spec().since) -> [RelayURL] {
    let opened = requests(bed, since: since)
    var closed: [RelayURL] = []
    for (socket, text) in sends(bed) {
      for request in opened where request.socket == socket && text == #"["CLOSE",""# + request.subscription + #""]"# {
        closed.append(request.relay)
      }
    }
    return closed
  }

  private struct Request {
    let socket: Int
    let subscription: String
    let relay: RelayURL
  }

  private static func requests(_ bed: SyncTestBed, since: Int64) -> [Request] {
    let relays = sockets(bed)
    return sends(bed).compactMap { socket, text in
      guard text.hasPrefix(#"["REQ",""#), text.contains(#""since":\#(since),"#), let relay = relays[socket] else {
        return nil
      }
      let subscription = text.dropFirst(8).prefix { $0 != "\"" }
      return Request(socket: socket, subscription: String(subscription), relay: relay)
    }
  }

  private static func sockets(_ bed: SyncTestBed) -> [Int: RelayURL] {
    var sockets: [Int: RelayURL] = [:]
    for case .open(let socket, let url) in bed.transport.actions { sockets[socket] = RelayURL(url) }
    return sockets
  }

  private static func sends(_ bed: SyncTestBed) -> [(Int, String)] {
    bed.transport.actions.compactMap { action in
      if case .send(let socket, let text) = action { (socket, text) } else { nil }
    }
  }
}
