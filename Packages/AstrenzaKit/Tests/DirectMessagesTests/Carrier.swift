import Compose
import DirectMessages
import NostrKit
import NostrTestSupport
import RelayCore
import Store
import StoreCore
import SyncCore
import Testing

/// The sync's outbox without relays: what a relay does with a wrap, the test says.
actor Carrier: MessageCarrier {
  private let store: GRDBStore
  /// Where people take messages, as the relays say; who is missing here, nobody answers about.
  var relays: [PublicKey: [RelayURL]] = [BoxBed.alice.publicKey: [RelayURL("wss://alice.example.com")]]
  var isStopped = false
  /// Lookups wait until they are cancelled.
  var isSilent = false
  private(set) var lookUps = 0
  /// What comes while the box waits for an answer, once.
  enum Step: CaseIterable { case lookUp, publish }
  private var comes: (at: Step, what: @Sendable () async throws -> Void)?

  struct Stopped: Error {}

  init(_ store: GRDBStore) { self.store = store }

  func set(_ person: TestSigner, _ relays: [RelayURL]?) { self.relays[person.publicKey] = relays }
  func set(isStopped new: Bool) { isStopped = new }
  func set(isSilent new: Bool) { isSilent = new }
  func during(_ step: Step, _ comes: @escaping @Sendable () async throws -> Void) { self.comes = (step, comes) }

  private func pass(_ step: Step) async throws {
    guard let comes, comes.at == step else { return }
    self.comes = nil
    try await comes.what()
  }

  func lookUpMessageRelays(of people: [PublicKey]) async -> [PublicKey: [RelayURL]] {
    lookUps += 1
    try? await pass(.lookUp)
    if isSilent {
      try? await Task.sleep(for: .seconds(3_600))
      return [:]
    }
    return relays.filter { people.contains($0.key) }
  }

  /// The account's own copy goes out without a list of the account's.
  func publish(wrap: Event) async throws {
    if isStopped { throw Stopped() }
    try await pass(.publish)
    let receiver = wrap.tags(named: "p").first?.value.flatMap(PublicKey.init(hex:))
    guard receiver == BoxBed.me.publicKey || receiver.flatMap({ relays[$0] })?.isEmpty == false else {
      throw NoMessageRelays()
    }
    let entry = OutboxEntry(
      event: wrap, createdAt: BoxBed.start, relays: [OutboxRelay(relay: RelayURL("wss://relay.example.com"))],
      isPlanned: true, account: BoxBed.me.publicKey)
    _ = try store.insert(try #require(VerifiedEvent(verifying: wrap)), outbox: entry, dropping: [])
  }

  func discard(_ id: EventID) { try? store.discardOutbox([id]) }

  /// The wraps that wait for a relay, by who they are for.
  func waiting(for person: TestSigner) throws -> [Event] {
    try store.outbox(account: BoxBed.me.publicKey).filter { $0.status == .waiting }.map(\.event)
      .filter { $0.tags(named: "p").first?.value == person.publicKey.hex }
  }

  func took(_ wrap: Event) throws { try store.removeOutbox(wrap.id) }

  func refused(_ wrap: Event) throws {
    var entry = try #require(try store.outbox(account: BoxBed.me.publicKey).first { $0.id == wrap.id })
    entry.relays[0].progress = .refused
    entry.relays[0].reason = "blocked: no"
    try store.saveOutbox(entry)
  }
}
