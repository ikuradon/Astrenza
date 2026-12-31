import AccountKeys
import Compose
import NostrCrypto
import NostrKit
import NostrTestSupport
import RelayCore
import StoreCore
import Sync
import SyncCore
import Testing
import TimelineSources

@testable import Astrenza

/// The editors of the account's profile and relays (docs/spec.md, "Profile and relays"), up to the sync that sends what
/// they write.
@MainActor
@Suite(.hangCap)
struct AccountRecordEditorTests {
  nonisolated static let signer = TestSigner(label: "editor")
  static let silent = RelayURL("wss://relay.example.com/silent")

  let backend = FakeBackend()
  let sync = FakeSync()
  let store = FixtureEventStore([])

  func writer() async throws -> AccountWriter {
    backend.timelineStore = store
    try backend.keys.save(Self.signer.accountKey, for: Self.signer.publicKey)
    let account = Self.signer.publicKey
    let writer = AccountWriter(
      account: account, activity: OwnActivityModel(account: account), backend: backend, now: { 1_700_000_100 })
    await writer.attach(sync)
    return writer
  }

  static func profile(_ content: String, at time: Int64) -> Event {
    signer.sign(createdAt: time, kind: 0, content: content)
  }

  static func relays(_ names: [String], at time: Int64 = 1_700_000_000) -> Event {
    signer.sign(createdAt: time, kind: 10_002, tags: names.map { ["r", url($0)] }, content: "")
  }

  static func url(_ name: String) -> String { "wss://relay.example.com/\(name)" }

  // MARK: Profile

  /// Without the relays' answer nothing is written, and the sheet stays open with what was typed and the reason. The
  /// next try goes on top of what another app wrote since.
  @Test func aProfileIsSavedOnTopOfTheNewestOne() async throws {
    store.add([Self.profile(#"{"name":"old","about":"old"}"#, at: 1_700_000_000)])
    let model = ProfileEditorModel(writer: try await writer())
    await model.open()
    #expect(model.fields[.name] == "old" && !model.canSave && !model.hasDisplayName)
    model.fields[.about] = "mine"
    await sync.setNewest(.profile, .unknown(silent: [Self.silent]))
    await model.save()
    #expect(model.problem == .newestUnknown(.profile, silent: [Self.silent]) && !model.isSaved && !model.isSaving)
    #expect(model.problem?.message.contains("No answer from relay.example.com.") == true)
    #expect(model.problem?.message.contains("under Your relays") == true && model.problem?.settingsPage == .ownRelays)
    #expect(model.fields[.about] == "mine" && model.canSave)
    #expect(await sync.published.isEmpty)

    await sync.setNewest(
      .profile, .newest(Self.profile(#"{"name":"theirs","about":"old","bot":true}"#, at: 1_700_000_050)))
    await model.save()
    #expect(model.isSaved && model.problem == nil)
    #expect(await sync.published.map(\.content) == [#"{"name":"theirs","about":"mine","bot":true}"#])
  }

  /// An address the user did not touch is not theirs to correct first.
  @Test func onlyAChangedFieldKeepsAProfileFromBeingSaved() async throws {
    let old = Self.profile(#"{"name":"me","picture":"http://example.com/me.png"}"#, at: 1_700_000_000)
    store.add([old])
    await sync.setNewest(.profile, .newest(old))
    let model = ProfileEditorModel(writer: try await writer())
    await model.open()
    model.fields[.website] = "http://example.com"
    #expect(await model.save() == .website)
    #expect(model.problems == [.website: .notHTTPS] && !model.isSaved)
    #expect(await sync.published.isEmpty)
    model.fields[.website] = "https://example.com"
    #expect(model.problems.isEmpty)
    #expect(await model.save() == nil && model.isSaved)
    #expect(await sync.published.count == 1)
  }

  // MARK: Relays

  @Test func theFirstRelaysAreSavedAsOneList() async throws {
    let model = OwnRelaysModel(writer: try await writer(), announce: { _ in })
    await model.open()
    #expect(model.isOpen && model.relays.isEmpty && !model.canSave && model.listProblem == nil)
    model.newRelay = " wss://relay.example.com/a "
    model.add()
    model.use(model.relays[0], for: .read)
    #expect(!model.canSave && model.listProblem?.contains("for writing") == true)
    // Typed and not added: Save takes it along.
    model.newRelay = "wss://relay.example.com/b"
    await model.save()
    #expect(
      model.problem == .newestUnknown(.relays, silent: []) && model.relays.map(\.url) == [Self.url("a"), Self.url("b")])
    #expect(await sync.published.isEmpty)

    await sync.setNewest(.relays, .none)
    await model.save()
    let list = try #require(await sync.published.first)
    #expect(list.kind == 10_002 && list.tags == [["r", Self.url("a"), "read"], ["r", Self.url("b")]])
    #expect(await sync.published.count == 1 && model.problem == nil)
  }

  /// What the screen shows after a save is what was saved: another app's new relay stays on the list.
  @Test func aRelayAnotherAppAddedMeanwhileStays() async throws {
    store.add([Self.relays(["a", "b"])])
    let model = OwnRelaysModel(writer: try await writer(), announce: { _ in })
    await model.open()
    model.remove(model.relays[0])
    await sync.setNewest(.relays, .newest(Self.relays(["a", "b", "theirs"], at: 1_700_000_050)))
    let saved = Task { await model.save() }
    await eventually { await !sync.published.isEmpty }
    await saved.value
    #expect(await sync.published.map(\.tags) == [Self.relays(["b", "theirs"]).tags])
    // For the relays the list adds; that nobody answered did not keep it from being saved.
    #expect(await sync.asked == [.relays, .profile, .follows])
  }

  /// A suggestion changes the edited list alone, and one that was put away stays away for 90 days, over launches.
  @Test func aSuggestionIsTakenIntoTheDraftOrPutAway() async throws {
    store.add([Self.relays(["a", "b", "c"])])
    let gone = try #require(RouteDiscovery.usableRelay(Self.url("b")))
    var record = RelayRecord()
    record.silent = [gone: 12 * 86_400]
    await sync.setRelayRecord(record)
    let writer = try await writer()
    let model = OwnRelaysModel(writer: writer, announce: { _ in })
    await model.open()
    let advice = try #require(model.advice.first)
    #expect(model.advice.map(\.reason) == [.silent(gone, days: 12)] && !model.hasChanges)
    model.take(advice)
    #expect(model.relays.map(\.url) == [Self.url("a"), Self.url("c")] && model.advice.isEmpty)
    #expect(model.canSave)
    #expect(await sync.published.isEmpty)
    model.revert()
    #expect(model.advice == [advice])

    let day: Int64 = 1_700_000_000
    model.suggestions?.now = { day }
    model.suggestions?.putAway(advice)
    #expect(model.advice.isEmpty)
    let next = OwnRelaysModel(writer: writer, announce: { _ in })
    next.suggestions?.now = { day + 89 * 86_400 }
    await next.open()
    #expect(next.advice.isEmpty)
    next.suggestions?.now = { day + 91 * 86_400 }
    await next.open()
    #expect(next.advice == [advice])
  }

  @Test func anAddressThatIsRefusedStaysInTheFieldAndAPrivateKeyIsNotRepeated() async throws {
    let model = OwnRelaysModel(writer: try await writer(), announce: { _ in })
    await model.open()
    model.newRelay = "ws://relay.example.com"
    model.add()
    #expect(model.refusal?.contains("ws://relay.example.com is not a usable relay") == true)
    #expect(model.newRelay == "ws://relay.example.com" && model.relays.isEmpty && model.isEdited)
    // Whole, and without its end.
    for length in [58, 30] {
      model.newRelay = "nsec1" + String(repeating: "q", count: length)
      #expect(model.refusal == nil)
      model.add()
      #expect(model.refusal?.contains("private key") == true && model.refusal?.contains("nsec1") == false)
    }
  }
}

extension FakeSync {
  func setRelayRecord(_ record: RelayRecord) { self.record = record }
  func relayRecord() -> RelayRecord { record }
}
