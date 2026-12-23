import FakeRelay
import NostrCrypto
import NostrKit
import NostrTestSupport
import RelayCore
import RelayPool
import Store
import SyncCore
import Testing

@testable import Sync

/// AUTH for an account with a signer, on the fake network with the throwaway test signer: who is asked, what the answer
/// changes, and what the next launch still knows (decision 0002, R13 and S3a).
@Suite(.serialized, .hangCap)
struct SyncShellAuthTests {
  typealias Fix = SyncFixtures

  struct Signer: EventSigner {
    let publicKey = Fix.account.publicKey

    func sign(_ draft: EventDraft) async throws -> Event {
      Fix.account.sign(createdAt: draft.createdAt, kind: draft.kind, tags: draft.tags, content: draft.content)
    }
  }

  @Sendable static func wantsAuth(_ config: inout FakeRelayConfig) { config.authRequiredForReads = true }

  /// Relays A and B want AUTH for reads. A, where author 0 writes, is one of the account's own write relays; B, author
  /// 1's only relay, is not.
  static func world(store: GRDBStore? = nil) throws -> SyncTestBed {
    let bed = try SyncWorld.make(
      notes: [1: Fix.notes(Fix.authors[1], count: 2)], configure: [Fix.relayA: wantsAuth, Fix.relayB: wantsAuth],
      store: store)
    bed.network.store([relayList(writes: [Fix.relayA], at: Fix.now - 100)], on: Fix.bootA)
    return bed
  }

  static func relayList(writes: [RelayURL], at time: Int64) -> Event {
    Fix.account.sign(
      createdAt: time, kind: 10_002,
      tags: [["r", Fix.own.string, "read"]] + writes.map { ["r", $0.string, "write"] }, content: "")
  }

  static func authenticated(_ bed: SyncTestBed, _ relay: RelayURL) -> Bool {
    bed.network.relay(relay)?.authenticated == [Fix.account.publicKey]
  }

  /// The world after the read-only start and the signer: relay B asks.
  static func asked() async throws -> (SyncTestBed, AuthQuestion) {
    let bed = try world()
    await bed.discoverAndStart()
    let readOnly = await bed.state
    #expect(readOnly.relays[Fix.relayA]?.cannotServe != nil && readOnly.relays[Fix.relayB]?.cannotServe != nil)
    #expect(readOnly.authQuestions.isEmpty)
    await bed.sync.setSigner(Signer())
    await bed.settle()
    let questions = await bed.state.authQuestions
    #expect(questions.map(\.relay) == [Fix.relayB], "the own relay is never asked about")
    return (bed, try #require(questions.first))
  }

  @Test func aSignerOpensTheRelaysThatCouldNotServeAndOnlyAnothersRelayAsks() async throws {
    let (bed, question) = try await Self.asked()
    #expect(Self.authenticated(bed, Fix.relayA))
    #expect(bed.network.relay(Fix.relayB)?.authEventsReceived.isEmpty == true, "nothing is signed before the answer")
    await bed.sync.answerAuth(question.id, .allow)
    await bed.settle()
    let state = await bed.state
    #expect(state.authQuestions.isEmpty)
    #expect(Self.authenticated(bed, Fix.relayB))
    #expect(state.plan?.unrouted.isEmpty == true)
    #expect(state.relays[Fix.relayB]?.liveSince != nil)
    #expect(try bed.store.events(matching: Filter(authors: [Fix.authors[1].publicKey], kinds: [1])).count == 2)
  }

  /// The relays of the account's kind 10050 hand its messages to nobody else, so they are its own: it says who it is
  /// there without a question, once the list came from another relay.
  @Test func aRelayForItsMessagesIsTheAccountsOwn() async throws {
    let wrap = Fix.authors[0].sign(
      createdAt: Fix.now - 100, kind: 1059, tags: [["p", Fix.account.publicKey.hex]], content: "sealed")
    let bed = try Self.world()
    bed.network.store([wrap], on: Fix.relayC)
    bed.network.state.withLock { $0.relays[Fix.relayC]?.config.authRequiredForReads = true }
    let list = Fix.account.sign(
      createdAt: Fix.now - 50, kind: 10_050, tags: [["relay", Fix.relayC.string]], content: "")
    bed.network.store([list], on: Fix.relayA)
    await bed.sync.setSigner(Signer())
    await bed.discoverAndStart()
    #expect(await SyncShellAccountRecordTests.answer(bed, .messageRelays) == .newest(list))
    var spec = QuerySpec(authors: [], kinds: [1059], tags: ["p": [Fix.account.publicKey.hex]])
    spec.relays = [Fix.relayC]
    spec.asksAgain = true
    let updates = await bed.sync.query(spec, readsLocal: false)
    await bed.settle()
    withExtendedLifetime(updates) {}
    #expect(try bed.store.event(id: wrap.id) == wrap)
    #expect(Self.authenticated(bed, Fix.relayC))
    #expect(await bed.state.authQuestions.map(\.relay) == [Fix.relayB])
  }

  /// A no: the relay is listed as one that cannot serve the account, and its author as unreadable, as without a signer.
  @Test func aNoListsTheRelay() async throws {
    let (bed, question) = try await Self.asked()
    await bed.sync.answerAuth(question.id, .deny)
    await bed.settle()
    let state = await bed.state
    #expect(state.authQuestions.isEmpty)
    #expect(state.relays[Fix.relayB]?.cannotServe == "AUTH declined by the user")
    #expect(state.plan?.unrouted[.cannotServe] == [Fix.authors[1].publicKey])
    #expect(bed.network.relay(Fix.relayB)?.authEventsReceived.isEmpty == true)
  }

  @Test(arguments: [AuthAnswer.allow, .deny])
  func theNextLaunchKnowsTheAnswer(_ answer: AuthAnswer) async throws {
    let (first, question) = try await Self.asked()
    await first.sync.answerAuth(question.id, answer)
    await first.settle()
    await first.sync.stop()
    let bed = try Self.world(store: first.store)
    await bed.sync.setSigner(Signer())
    await bed.sync.launch()
    await bed.sync.startHome()
    await bed.settle()
    #expect(await bed.state.authQuestions.isEmpty)
    #expect(Self.authenticated(bed, Fix.relayB) == (answer == .allow))
    #expect(Self.authenticated(bed, Fix.relayA))
  }

  /// Relay B becomes one of the account's own write relays while its question is open: the list a discovery brings
  /// settles the question.
  @Test func aNewRelayListMakesARelayTheAccountsOwn() async throws {
    let (bed, _) = try await Self.asked()
    bed.network.store([Self.relayList(writes: [Fix.relayB], at: Fix.now - 10)], on: Fix.bootA)
    await bed.sync.discover()
    await bed.settle()
    #expect(await bed.state.authQuestions.isEmpty)
    #expect(Self.authenticated(bed, Fix.relayB))
  }

  /// A relay whose AUTH failed stays quiet on its connection until the user pulls to refresh.
  @Test func aPullToRefreshTriesAFailedAuthAgain() async throws {
    let bed = try Self.world()
    let signer = FailsOnce()
    await bed.sync.setSigner(signer)
    await bed.discoverAndStart()
    #expect(!Self.authenticated(bed, Fix.relayA))
    let refresh = Task { await bed.sync.refresh() }
    guard await spin(until: { await bed.state.resuming }) else { return }
    await bed.settle()
    _ = await refresh.value
    #expect(Self.authenticated(bed, Fix.relayA))
  }
}

/// Fails the first request for each relay (the user cancelled it), then signs.
private actor FailsOnce: EventSigner {
  struct Cancelled: Error {}

  nonisolated let publicKey = SyncFixtures.account.publicKey
  private var failed: Set<String> = []

  func sign(_ draft: EventDraft) throws -> Event {
    if failed.insert(draft.tags.first?.value ?? "").inserted { throw Cancelled() }
    return SyncFixtures.account.sign(
      createdAt: draft.createdAt, kind: draft.kind, tags: draft.tags, content: draft.content)
  }
}
