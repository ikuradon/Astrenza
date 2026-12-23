import FakeRelay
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

/// What an account wrote goes out while another one is shown (`Sync.sendOutbox`): nobody can be asked anything, and
/// nothing of its Home is read.
@Suite(.serialized, .hangCap)
struct SyncShellSendOutboxTests {
  typealias Fix = SyncFixtures
  typealias Outbox = SyncShellOutboxTests

  /// A `sendOutbox()` call under way, and whether it returned.
  final class Sending: Sendable {
    private let returned = Mutex(false)

    var hasEnded: Bool { returned.withLock { $0 } }

    /// Returns once the sync has the call.
    static func start(on bed: SyncTestBed) async -> Sending {
      let sending = Sending()
      Task {
        await bed.sync.sendOutbox()
        sending.returned.withLock { $0 = true }
      }
      _ = await spin(until: { await bed.sync.outboxWork.isUnattended })
      await bed.settle()
      return sending
    }

    func ends() async -> Bool { await spin(until: { hasEnded }, "the outbox went on") }
  }

  /// A store with these events of the account waiting, as closing the app offline leaves them.
  static func waiting(_ posts: [Event], known: [Event] = []) async throws -> GRDBStore {
    let bed = try Outbox.world()
    _ = try bed.store.insert(known.map { try #require(VerifiedEvent(verifying: $0)) }, from: nil)
    await Outbox.offline(bed)
    for post in posts { try await bed.sync.publish(post) }
    await bed.sync.stop()
    return bed.store
  }

  static func opened(_ bed: SyncTestBed) -> Set<RelayURL> {
    Set(bed.transport.actions.compactMap { if case .open(_, let url) = $0 { RelayURL(url) } else { nil } })
  }

  /// A reply waits, and one of the account's own relays wants AUTH, which needs no question. Nothing is opened in the
  /// background; then only the relays the reply is for and the index relay with their reader's list are.
  @Test func itSendsWhatWaitsAndReadsNothingElse() async throws {
    let reply = Outbox.post(to: [Outbox.person])
    let bed = try Outbox.world(store: try await Self.waiting([reply]), own: { $0.authRequiredForWrites = true })
    await bed.sync.setSigner(SyncShellAuthTests.Signer())
    await bed.sync.setForeground(false)
    let sending = await Sending.start(on: bed)
    #expect(Self.opened(bed).isEmpty && !sending.hasEnded)
    await bed.sync.setForeground(true)
    await bed.settle()
    guard await sending.ends() else { return }
    for relay in [Fix.own, Fix.relayA, Fix.relayC] { #expect(Outbox.holds(relay, reply, in: bed), "\(relay)") }
    #expect(Self.opened(bed) == [Fix.own, Fix.relayA, Fix.relayC, Outbox.index])
    #expect(try bed.store.outbox(account: Fix.account.publicKey).isEmpty)
    #expect(await bed.sync.sessions.isEmpty)
    #expect(await bed.state.discovery == DiscoveryState())
  }

  @Test func withNothingToSendItOpensNoConnection() async throws {
    let bed = try Outbox.world()
    let sending = await Sending.start(on: bed)
    guard await sending.ends() else { return }
    #expect(Self.opened(bed).isEmpty)
  }

  /// Relay B asks who writes, and only the user could say. The reply still waits for it, without being sent there again
  /// and again, and goes out once the account is shown and the user said yes.
  @Test func aRelayThatWouldAskIsLeftToTheAccountsNextRun() async throws {
    let list = Outbox.person.sign(createdAt: Fix.now - 50, kind: 10_002, tags: [["r", Fix.relayB.string]], content: "")
    let reply = Outbox.post(to: [Outbox.person])
    let store = try await Self.waiting([reply], known: [list])
    func world() async throws -> SyncTestBed {
      let bed = try SyncWorld.make(configure: [Fix.relayB: { $0.authRequiredForWrites = true }], store: store)
      await bed.sync.setSigner(SyncShellAuthTests.Signer())
      return bed
    }
    let sender = try await world()
    guard await Sending.start(on: sender).ends() else { return }
    #expect(Outbox.holds(Fix.own, reply, in: sender) && !Outbox.holds(Fix.relayB, reply, in: sender))
    #expect(sender.network.relay(Fix.relayB)?.authEventsReceived.isEmpty == true)
    let entry = try #require(try store.outbox(account: Fix.account.publicKey).first)
    #expect(entry.relays.first { $0.relay == Fix.relayB }?.progress == .waiting)
    #expect(entry.relays.first { $0.relay == Fix.relayB }?.attempts == 1)
    await sender.sync.stop()

    let shown = try await world()
    await shown.discoverAndStart()
    let question = try #require(await shown.state.authQuestions.first { $0.relay == Fix.relayB })
    await shown.sync.answerAuth(question.id, .allow)
    await shown.settle()
    #expect(Outbox.holds(Fix.relayB, reply, in: shown))
  }

  /// One post no relay took before, and one whose only relay left the user said no to: both are the user's to look at.
  @Test func whatNoRelayTookDoesNotKeepItRunning() async throws {
    let bed = try Outbox.world(own: { $0.authRequiredForWrites = true })
    let account = Fix.account.publicKey
    let asking = RelayURL("wss://asks.example.com")
    bed.network.add(Fix.relay(asking) { $0.authRequiredForWrites = true })
    try bed.store.save([asking: .deny], account: account)
    // The account's only write relay, which refused both: a waiting post would get another one its list names.
    let list = Fix.account.sign(createdAt: Fix.now - 50, kind: 10_002, tags: [["r", Fix.own.string]], content: "")
    _ = try bed.store.insert([try #require(VerifiedEvent(verifying: list))], from: nil)
    let failed = OutboxRelay(relay: Fix.own, progress: .refused, reason: "blocked: no")
    for (post, relays) in [
      (Outbox.post("refused"), [failed]), (Outbox.post("denied"), [failed, OutboxRelay(relay: asking)]),
    ] {
      let entry = OutboxEntry(event: post, createdAt: Fix.now, relays: relays, isPlanned: true)
      _ = try bed.store.insert(try #require(VerifiedEvent(verifying: post)), outbox: entry, dropping: [])
    }
    await bed.sync.setSigner(SyncShellAuthTests.Signer())
    guard await Sending.start(on: bed).ends() else { return }
    #expect(try bed.store.outbox(account: account).map(\.status) == [.failed, .failed])
    #expect(bed.network.relay(asking)?.authEventsReceived.isEmpty == true)
    #expect(Self.opened(bed) == [asking])
  }

  /// The account is opened while its post is on its way to relays that do not answer: the next sync sends it.
  @Test func stoppedInTheMiddleItLosesNothing() async throws {
    let post = Outbox.post()
    let store = try await Self.waiting([post])
    let bed = try Outbox.world(store: store)
    for relay in [Fix.own, Fix.relayA] { bed.network.setSilent(relay) }
    let sending = await Sending.start(on: bed)
    #expect(!sending.hasEnded && Self.opened(bed) == [Fix.own, Fix.relayA])
    await bed.sync.stop()
    guard await sending.ends() else { return }
    let next = try Outbox.world(store: store)
    await next.sync.launch()
    await next.settle()
    #expect(Outbox.holds(Fix.own, post, in: next) && Outbox.holds(Fix.relayA, post, in: next))
  }
}
