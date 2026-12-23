import FakeRelay
import NostrCrypto
import NostrKit
import NostrTestSupport
import RelayCore
import RelayPool
import Store
import StoreCore
import SyncCore
import Synchronization
import Testing

@testable import Sync

/// Where wrapped messages go (spec, "Direct messages"): to the relays their receiver takes messages on, and nowhere
/// else.
@Suite(.serialized, .hangCap)
struct SyncShellMessageTests {
  typealias Fix = SyncFixtures
  typealias Outbox = SyncShellOutboxTests

  static let person = Fix.authors[1]
  static let inbox = RelayURL("wss://inbox.example.com")

  static func list(of signer: TestSigner, _ relays: RelayURL...) -> Event {
    signer.sign(createdAt: Fix.now - 40, kind: 10_050, tags: relays.map { ["relay", $0.string] }, content: "")
  }

  static func wrap(for person: TestSigner, by key: String) -> Event {
    TestSigner(label: key).sign(
      createdAt: Fix.now - 1_000, kind: 1_059, tags: [["p", person.publicKey.hex]], content: "sealed")
  }

  /// The answer, with the time gone that silent relays take.
  static func relays(of person: TestSigner, in bed: SyncTestBed) async -> [RelayURL]? {
    let found = Mutex<[PublicKey: [RelayURL]]?>(nil)
    let question = Task {
      let answer = await bed.sync.lookUpMessageRelays(of: [person.publicKey])
      found.withLock { $0 = answer }
    }
    while found.withLock({ $0 == nil }) {
      await bed.settle()
      await bed.advance(by: .seconds(15))
      await Task.yield()
    }
    await question.value
    return found.withLock { $0 }?[person.publicKey]
  }

  /// Neither the account's write relays nor the person's read relays get to see a wrap, and a message written offline
  /// is sent by the next launch.
  @Test func aWrapGoesToItsReceiversMessageRelaysOnly() async throws {
    let first = try Outbox.world()
    first.network.add(Fix.relay(Self.inbox))
    for event in [Self.list(of: Self.person, Self.inbox), Self.list(of: Fix.account, Fix.relayC)] {
      _ = try first.store.insert([try #require(VerifiedEvent(verifying: event))], from: nil)
    }
    await Outbox.offline(first)
    let (theirs, own) = (Self.wrap(for: Self.person, by: "one time"), Self.wrap(for: Fix.account, by: "another time"))
    // The second time by a caller that did not hear of the first one.
    for wrap in [theirs, own, theirs] { try await first.sync.publish(wrap: wrap) }
    #expect(try first.store.outbox(account: Fix.account.publicKey).map(\.id).sorted() == [theirs.id, own.id].sorted())
    await first.sync.stop()

    let second = try Outbox.world(store: first.store)
    second.network.add(Fix.relay(Self.inbox))
    await second.sync.launch()
    await second.settle()
    #expect(try second.store.outbox(account: Fix.account.publicKey).isEmpty)
    let relays = [Self.inbox, Fix.relayC, Fix.own, Fix.relayA, Outbox.index, Fix.bootA, Fix.bootB]
    #expect(relays.filter { Outbox.holds($0, theirs, in: second) } == [Self.inbox])
    #expect(relays.filter { Outbox.holds($0, own, in: second) } == [Fix.relayC])
  }

  private struct Refusing: EventSigner {
    let publicKey = Fix.account.publicKey
    func sign(_ draft: EventDraft) async throws -> Event { throw CancellationError() }
  }

  /// A relay of the account's list that leaves messages out for a stranger without a word: the account says who it is
  /// before it asks. Where that fails, what the relay sends is no proof that it has no more, and the next question
  /// starts from the top.
  @Test(arguments: [true, false]) func aRelayThatHoldsMessagesBackIsNotTakenForEmpty(signs: Bool) async throws {
    let bed = try Outbox.world()
    var config = FakeRelayConfig(url: Self.inbox)
    (config.challengeOnConnect, config.withholdsMessages) = (true, true)
    let wrap = Self.wrap(for: Fix.account, by: "one time")
    bed.network.add(FakeRelay(config: config, events: [wrap]))
    _ = try bed.store.insert(
      [try #require(VerifiedEvent(verifying: Self.list(of: Fix.account, Self.inbox)))], from: nil)
    await bed.sync.setSigner(signs ? SyncShellAuthTests.Signer() : Refusing())
    await bed.sync.launch()
    await bed.settle()
    var spec = QuerySpec(authors: [], kinds: [1_059], tags: ["p": [Fix.account.publicKey.hex]])
    (spec.relays, spec.asksAgain) = ([Self.inbox], true)
    let updates = await bed.sync.query(spec, readsLocal: false)
    await bed.settle()
    withExtendedLifetime(updates) {}
    #expect(bed.network.relay(Self.inbox)?.authenticated == (signs ? [Fix.account.publicKey] : []))
    #expect(try bed.store.event(id: wrap.id) == (signs ? wrap : nil))
    #expect(await bed.sync.queryCoverage(spec).isEmpty == !signs)
    #expect(await bed.state.authQuestions.isEmpty)
  }

  /// Without a list of the receiver's there is nowhere to send it.
  @Test func aWrapForNowhereIsRefused() async throws {
    let bed = try Outbox.world()
    let wrap = Self.wrap(for: Self.person, by: "one time")
    await #expect(throws: NoMessageRelays.self) { try await bed.sync.publish(wrap: wrap) }
    await #expect(throws: PublishError.notVerified) { try await bed.sync.publish(wrap: Outbox.post()) }
    #expect(try bed.store.event(id: wrap.id) == nil)
  }

  /// The person's relay list is on the index relay, their list for messages on the relay that one names. Once those
  /// say there is none, there is none; a silent one says nothing.
  @Test func aPersonsMessageRelaysAreLookedUp() async throws {
    let bed = try Outbox.world()
    await bed.discoverAndStart()
    let writes = Self.person.sign(
      createdAt: Fix.now - 30, kind: 10_002, tags: [["r", Fix.relayC.string, "write"]], content: "")
    bed.network.store([writes], on: Outbox.index)
    #expect(await Self.relays(of: Self.person, in: bed) == [])
    bed.network.store([Self.list(of: Self.person, Self.inbox)], on: Fix.relayC)
    #expect(await Self.relays(of: Self.person, in: bed) == [Self.inbox])
    let silent = Fix.authors[2]
    bed.network.store(
      [silent.sign(createdAt: Fix.now - 30, kind: 10_002, tags: [["r", Self.inbox.string]], content: "")],
      on: Outbox.index)
    #expect(await Self.relays(of: silent, in: bed) == nil)
  }
}
