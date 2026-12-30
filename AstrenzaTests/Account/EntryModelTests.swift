import NostrKit
import Sync
import SyncCore
import Testing

@testable import Astrenza

@MainActor @Suite(.hangCap)
struct EntryModelTests {
  let backend = FakeBackend()
  let confirmed = Confirmed()

  @MainActor final class Confirmed {
    var sessions: [AccountSession] = []
  }

  func model() -> EntryModel {
    EntryModel(backend: backend) { [confirmed] in confirmed.sessions.append($0) }
  }

  @Test func anEntryThatIsNeitherKindIsRefusedWithoutEchoingIt() async {
    let model = model()
    model.text = "not-an-address"
    await model.lookUp()
    #expect(model.status == .failed(.unrecognised))
    #expect(!EntryProblem.unrecognised.message.contains("not-an-address"))
    #expect(backend.syncs.isEmpty)
  }

  @Test(arguments: [
    NIP05LookupError.notAPublicHost, .redirectRefused, .notHTTPS, .network, .timedOut, .status(404), .tooLarge,
    .invalidDocument("reader@example.com"), .nameNotFound, .otherKey,
  ])
  func aFailedLookupIsShownWithoutTheAddress(error: NIP05LookupError) async {
    backend.nip05.answer = .failure(error)
    let model = model()
    model.text = "reader@example.com"
    await model.lookUp()
    #expect(model.status == .failed(.lookup(error)))
    let message = EntryProblem.lookup(error).message
    #expect(!message.isEmpty)
    #expect(!message.contains("reader"))
    #expect(!message.contains("example.com"))
  }

  @Test func aFoundAccountShowsItsSummaryAndConfirmsIntoItsSession() async throws {
    let model = model()
    model.text = "  reader@example.com "
    await model.lookUp()
    let sync = try #require(backend.lastSync)
    #expect(model.status == .discovering(nil))
    #expect(await sync.calls == ["followLifecycle", "discover"])
    await sync.publish { $0.discovery.phase = .running(.contactLists) }
    await eventually { model.status == .discovering(.contactLists) }
    await sync.finishDiscovery()
    await eventually { model.status == .found(FixtureData.summary(FixtureData.account)) }
    guard case .found(let summary) = model.status else { return }
    #expect(summary.name == "Example Reader")
    #expect(summary.followCount == 120)
    await model.confirm()
    #expect(confirmed.sessions.map(\.account) == [FixtureData.account])
    #expect(model.session == nil)
    #expect(await sync.count("stop") == 0)
  }

  /// No relay answered: that is not an account without anything. It cannot be opened, and is asked for again with what was
  /// entered.
  @Test func aSilentLookUpIsNoAccountAndCanBeTriedAgain() async throws {
    let model = model()
    model.text = FixtureData.writerNsec
    await model.lookUp()
    let sync = try #require(backend.lastSync)
    await sync.publish {
      ($0.discovery.phase, $0.discovery.isUnanswered) = (.finished, true)
      $0.discovery.account = AccountSummary(DiscoveryResult(account: FixtureData.writerKey.publicKey))
    }
    await eventually { model.status == .unanswered }
    await model.confirm()
    #expect(confirmed.sessions.isEmpty && model.canLookUp)
    await model.lookUp()
    #expect(await sync.count("discover") == 2)
    #expect(backend.syncs.count == 1 && model.opensWriting)
    await sync.publish { $0.discovery = DiscoveryState() }
    await sync.finishDiscovery(account: FixtureData.writerKey.publicKey)
    await eventually { if case .found = model.status { true } else { false } }
  }

  /// It waits for the network, says so, and goes on by itself.
  @Test func aLookUpWithoutANetworkSaysSo() async throws {
    let model = model()
    model.text = "reader@example.com"
    await model.lookUp()
    let sync = try #require(backend.lastSync)
    await sync.publish { ($0.discovery.phase, $0.paused) = (.running(.account), .networkPathDown) }
    await eventually { model.status == .offline }
    await sync.publish { $0.paused = nil }
    await eventually { model.status == .discovering(.account) }
  }

  @Test func anNpubNeedsNoLookup() async throws {
    backend.nip05.answer = .failure(.network)
    let model = model()
    model.text = try NIP19Entity.npub(FixtureData.key(7)).bech32()
    await model.lookUp()
    #expect(model.status == .discovering(nil))
    #expect(model.session?.account == FixtureData.key(7))
  }

  @Test func editingTheEntryDropsTheDiscovery() async throws {
    let model = model()
    model.text = "reader@example.com"
    await model.lookUp()
    let sync = try #require(backend.lastSync)
    model.text = "other@example.com"
    #expect(model.status == .editing)
    #expect(model.session == nil)
    await eventually { await sync.count("stop") == 1 }
    await model.confirm()
    #expect(confirmed.sessions.isEmpty)
  }

  @Test func confirmingBeforeDiscoveryFinishedDoesNothing() async {
    let model = model()
    model.text = "reader@example.com"
    await model.lookUp()
    await model.confirm()
    #expect(confirmed.sessions.isEmpty)
  }

  @Test func pasteTakesTheFirstStringTrimmed() {
    let model = model()
    model.paste([])
    #expect(model.text.isEmpty)
    model.paste(["  npub1example \n", "second"])
    #expect(model.text == "npub1example")
    #expect(model.canLookUp)
  }

  @Test func anEmptyEntryCannotBeLookedUp() async {
    let model = model()
    model.text = "   "
    #expect(!model.canLookUp)
    await model.lookUp()
    #expect(model.status == .editing)
  }
}
