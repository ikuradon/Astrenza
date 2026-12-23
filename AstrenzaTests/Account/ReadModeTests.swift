import NostrCrypto
import NostrKit
import NostrTestSupport
import RelayCore
import StoreCore
import Sync
import SyncCore
import Testing

@testable import Astrenza

/// "My relays only" in the settings (docs/spec.md, "Relays and data"): who can turn it on, and whom it says are missing.
@MainActor @Suite(.hangCap)
struct ReadModeTests {
  let backend = FakeBackend()
  let me = TestSigner(label: "read-mode-me")

  /// The settings of an account whose discovery found these read relays and 120 follows.
  func model(ownRelays: [RelayURL]) async throws -> (SettingsModel, FakeSync) {
    let session = try AccountSession(account: me.publicKey, backend: backend)
    await session.start()
    let sync = try #require(backend.lastSync)
    try await finish(sync, session, ownRelays: ownRelays)
    let model = SettingsModel(session: session) { _ in }
    await model.findOwnRelays()
    return (model, sync)
  }

  func finish(_ sync: FakeSync, _ session: AccountSession, ownRelays: [RelayURL]) async throws {
    var found = DiscoveryResult(account: me.publicKey)
    found.ownReadRelays = ownRelays
    found.follows = FixtureData.follows
    let summary = AccountSummary(found)
    await sync.publish {
      $0.discovery.phase = .finished
      $0.discovery.account = summary
    }
    await eventually { session.state.discovery.account == summary }
  }

  /// Nothing could be read then. The account reads only here: nobody can make it a list, so the reason sends to nowhere.
  @Test func anAccountWithoutARelayListCannotTurnItOn() async throws {
    let (model, _) = try await model(ownRelays: [])
    #expect(!model.canChooseMode)
    #expect(model.modeProblem?.contains("no relay list") == true)
    model.draft.mode = .ownRelays
    #expect(!model.canSave)
    await model.save()
    #expect(backend.saved.isEmpty)
  }

  /// A relay list made a moment ago under "Your relays" counts before the sync looked for it again; one that names no
  /// relay to read from does not.
  @Test(arguments: [("read", true), ("write", false)])
  func aListMadeHereCountsAtOnce(marker: String, canTurnOn: Bool) async throws {
    var store = InMemoryStore()
    let list = me.sign(
      createdAt: 1_800_000_000, kind: 10_002, tags: [["r", "wss://relay.example.com", marker]], content: "")
    _ = store.insert([try #require(VerifiedEvent(verifying: list))], from: nil)
    backend.timelineStore = store
    let (model, _) = try await model(ownRelays: [])
    #expect(model.canChooseMode == canTurnOn)
    model.draft.mode = .ownRelays
    #expect(model.canSave == canTurnOn)
  }

  /// The number is said before the setting is saved. The relays are asked once, however often the screens look, and again
  /// after a relay did not answer or the sync started anew.
  @Test func theSettingSaysHowManyPeopleAreMissing() async throws {
    let (model, sync) = try await model(ownRelays: FixtureData.relays)
    #expect(model.canChooseMode && model.modeProblem == nil && model.missingPeople == nil)
    model.session.lookForUnseenFollows()
    await eventually { await sync.unseen.asked == 1 && !model.session.unseen.isAsking }
    #expect(model.missingPeople == nil, "a relay did not answer")

    await sync.setUnseen(FixtureData.unseenFollows)
    model.session.lookForUnseenFollows()
    model.session.lookForUnseenFollows()
    await eventually { model.missingPeople?.hasPrefix("Nothing was found there from 2 of the 120 people") == true }
    model.session.lookForUnseenFollows()
    #expect(await sync.unseen.asked == 2)

    model.draft.mode = .ownRelays
    await model.save()
    let next = try #require(backend.lastSync)
    #expect(backend.syncs.count == 2 && backend.saved[me.publicKey]?.mode == .ownRelays)
    await next.setUnseen([])
    try await finish(next, model.session, ownRelays: FixtureData.relays)
    model.session.lookForUnseenFollows()
    await eventually { model.missingPeople?.hasPrefix("Something was found there from everybody") == true }
  }
}

extension FakeSync {
  func setUnseen(_ people: [PublicKey]?) { unseen.people = people }
}
