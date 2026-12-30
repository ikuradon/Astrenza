import NostrKit
import NostrTestSupport
import RelayCore
import Testing

@testable import SyncCore

/// How much of a discovery is there, for the planet that turns meanwhile (docs/spec.md, "While something loads").
struct DiscoveryShareTests {
  private static let account = TestSigner(label: "discovery-share-account")
  private static let own = RelayURL("wss://own.example.com")
  private static let follows = (1...3).map { TestSigner(label: "discovery-share-\($0)").publicKey }

  /// The same relays are asked in every phase. That all of them answered the first one is not the whole, and what is
  /// there never grows less.
  @Test(arguments: [ReadMode.outbox, .ownRelays])
  func theOrbitIsFullOnlyWhenEverythingWasFound(mode: ReadMode) {
    let stored = [
      Self.account.sign(createdAt: 10, kind: 3, tags: Self.follows.map { ["p", $0.hex] }, content: ""),
      Self.account.sign(createdAt: 10, kind: 10_002, tags: [["r", Self.own.string]], content: ""),
    ]
    var machine = DiscoveryMachine(account: Self.account.publicKey, mode: mode)
    var queue = machine.handle(.start, now: .zero)
    var parts: [DiscoveryMachine.Phase: [Double]] = [:]
    var all: [Double] = []
    func note() {
      guard let part = machine.answers.part else { return }
      parts[machine.phase, default: []].append(part)
      all.append(part)
    }
    while !queue.isEmpty {
      switch queue.removeFirst() {
      case .submit(_, let spec):
        let answer = stored.filter { event in spec.filters.contains { $0.matches(event) } }
        queue += machine.handle(.events(spec.id, answer), now: .zero)
        queue += machine.handle(.finished(spec.id), now: .zero)
      case .lookupNIP05(let authors):
        for author in authors {
          queue += machine.handle(.nip05(author, relays: nil), now: .zero)
          note()
        }
      default: break
      }
      note()
    }
    #expect(all == all.sorted() && machine.phase == .done && all.last == 1)
    #expect(parts.filter { $0.key != .done }.values.joined().allSatisfy { $0 < 1 }, "\(parts)")
    // Every phase takes it on.
    #expect(Set(parts.values.compactMap { $0.max() }).count == parts.count)
    #expect(parts.count == (mode == .outbox ? 6 : 2))
  }
}
