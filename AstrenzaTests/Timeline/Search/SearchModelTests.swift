import DebugTimelineWorld
import HomeTimeline
import NostrKit
import RelayCore
import Sync
import SyncCore
import Testing

@testable import Astrenza
@testable import TimelineSources

/// The Search tab on the session's fake sync (docs/spec.md, "Search and hashtags"): this device at once, relays only
/// when asked, and a private key nowhere.
@MainActor @Suite(.hangCap)
struct SearchModelTests {
  let backend = FakeBackend()
  let alice = TestSigner(label: "search-model-alice")
  let bob = TestSigner(label: "search-model-bob")
  let searching = FixtureData.relays[1]

  func note(_ second: Int64, _ text: String, by author: TestSigner? = nil) -> Event {
    (author ?? alice).sign(createdAt: second, kind: 1, content: text)
  }

  func profile(_ name: String, of person: TestSigner) -> Event {
    person.sign(createdAt: 1, kind: 0, content: #"{"name":"\#(name)"}"#)
  }

  /// A model that runs over `stored`; one of the account's read relays searches when `searches`.
  func running(
    _ stored: [Event], searches: Bool = true, account: PublicKey = FixtureData.account, in list: SearchedList? = nil
  ) async throws -> Running {
    let store = RecordingStore(stored)
    backend.timelineStore = store
    let session = try AccountSession(account: account, backend: backend)
    await session.start()
    let sync = try #require(backend.lastSync)
    await sync.setAuthors([account, bob.publicKey])
    await sync.finishDiscovery()
    let relay = searching
    if searches { await sync.publish { $0.relays[relay, default: RelayDiagnostics()].searches = true } }
    let model = SearchModel(session: session, in: list, pause: .zero)
    let task = Task { await model.run() }
    await eventually {
      model.isReady && (model.relays != nil) == searches && session.state.discovery.phase == .finished
    }
    return Running(model: model, sync: sync, task: task)
  }

  struct Running {
    let model: SearchModel
    let sync: FakeSync
    let task: Task<Void, Never>
  }

  /// Typing reads this device alone. The search key asks the relay that searches, for posts only; what it finds comes
  /// in its order below the device's, a post both have once.
  @Test func relaysGetTheWordsOnlyWhenAsked() async throws {
    let stored = [note(100, "a long walk"), note(300, "Walk home"), note(200, "nothing here")]
    let run = try await running(stored + [profile("Walker", of: alice), profile("Walter", of: bob)])
    defer { run.task.cancel() }
    let (model, sync) = (run.model, run.sync)
    let finds = [note(50, "walk one", by: bob), stored[0], note(400, "walk two", by: bob)]
    await sync.setSearchFinds([[finds[0], finds[1]], [finds[2]]])
    for text in ["w", "wal", "walk"] { model.text = text }
    await eventually { !model.isReading }
    #expect(model.source.people.map(\.id) == [alice.publicKey])
    #expect(model.source.stored == [stored[1].id, stored[0].id])
    #expect(await sync.queries.isEmpty, "the words left this device while they were typed")

    model.submit()
    await eventually { if case .ended = model.asking { true } else { false } }
    #expect(model.source.found == [finds[0].id, finds[2].id])
    let asked = await sync.queries.map(\.spec)
    #expect(asked.map(\.search) == ["walk"] && asked.map(\.relays) == [[searching]])
    #expect(asked.map(\.kinds) == [[1]] && asked.map(\.recordsCoverage) == [false])

    // Those the account follows come first.
    model.text = "wal"
    await eventually { model.source.people.count == 2 }
    #expect(model.source.people.map(\.id) == [bob.publicKey, alice.publicKey])
    #expect(model.source.found.isEmpty && model.asking == .notAsked)
  }

  /// A key pasted alone, inside a text, or only its beginning: it leaves the field, which is made anew, and the search
  /// key then has nothing to ask.
  @Test(arguments: [
    FixtureData.writerNsec, "nostr:" + FixtureData.writerNsec, "my key is \(FixtureData.writerNsec) ok",
    String(FixtureData.writerNsec.prefix(20)),
  ])
  func aPrivateKeyIsTakenOutAndNeverAsked(text: String) async throws {
    let run = try await running([])
    defer { run.task.cancel() }
    let (model, sync) = (run.model, run.sync)
    model.text = text
    #expect(model.text.isEmpty && model.term == .empty)
    #expect(model.keyRefused && model.keysTaken == 1)
    model.submit()
    model.askRelays()
    #expect(model.asking == .notAsked)
    #expect(await sync.queries.isEmpty)
    model.text = "walk"
    #expect(!model.keyRefused)
  }

  /// 64 hexadecimal digits may be a private key: they are looked for here and go to no relay and no domain.
  @Test(arguments: ["", "#", "word "], ["", "@example.com"])
  func whatCouldBeAKeyStaysOnThisDevice(before: String, after: String) async throws {
    let run = try await running([])
    defer { run.task.cancel() }
    let (model, sync) = (run.model, run.sync)
    model.open = { Issue.record("opened \($0)") }
    model.text = before + String(repeating: "0f", count: 32) + after
    model.submit()
    await eventually { !model.isReading }
    #expect(!model.isAskable && model.asking == .notAsked && model.lookup == nil)
    #expect(await sync.queries.isEmpty)
  }

  /// Without a relay that searches nothing is asked. One entered here is kept with the account's settings, and the sync
  /// goes on; the account's own search list goes before it.
  @Test func aRelayForSearchesCanBeEntered() async throws {
    let run = try await running([], searches: false)
    defer { run.task.cancel() }
    let (model, sync) = (run.model, run.sync)
    model.text = "walk"
    model.submit()
    #expect(model.asking == .notAsked)
    for refused in ["search.example.com", "ws://search.example.com", "wss://purplepag.es"] {
      model.newRelay = refused
      await model.addRelay()
      #expect(model.relays == nil && model.relayRefusal != nil && model.newRelay == refused)
    }
    // A key pasted there is not kept, not even in the field.
    model.newRelay = "wss://\(FixtureData.writerNsec)"
    await model.addRelay()
    #expect(model.relays == nil && model.relayRefusal != nil && model.newRelay.isEmpty && model.keysTaken == 1)
    model.newRelay = " wss://search.example.com "
    await model.addRelay()
    #expect(model.relays?.relays == [RelayURL("wss://search.example.com")] && model.relays?.source == .device)
    #expect(backend.saved[FixtureData.account]?.searchRelay == "wss://search.example.com")
    #expect(backend.syncs.count == 1, "the sync was restarted")
    #expect(await sync.queries.isEmpty, "entering a relay asked it")

    model.submit()
    await eventually { if case .ended = model.asking { true } else { false } }
    #expect(await sync.queries.map(\.spec.relays) == [[RelayURL("wss://search.example.com")]])
    await model.forgetRelay()
    #expect(model.relays == nil)
  }

  /// An address is asked from its domain only on the search key; then it opens the profile, or says why not.
  @Test func anAddressOpensItsProfileWhenAsked() async throws {
    let run = try await running([])
    defer { run.task.cancel() }
    let model = run.model
    var opened: [SearchModel.Target] = []
    model.open = { opened.append($0) }
    backend.nip05.answer = .failure(.nameNotFound)
    model.text = "alice@example.com"
    #expect(model.lookup == nil && opened.isEmpty)
    model.submit()
    await eventually { if case .failed = model.lookup { true } else { false } }
    backend.nip05.answer = .success(alice.publicKey)
    model.submit()
    await eventually { opened == [.profile(alice.publicKey)] }
    #expect(model.lookup == nil)
  }

  /// A post that names itself opens as soon as it is whole, with the relays its address names.
  @Test func aPostsAddressOpensIt() throws {
    let session = try AccountSession(account: FixtureData.account, backend: backend)
    let model = SearchModel(session: session, pause: .zero)
    var opened: [SearchModel.Target] = []
    model.open = { opened.append($0) }
    let id = note(1, "named").id
    let pointer = EventPointer(id: id, relays: ["wss://relay.example.com/one"], author: alice.publicKey)
    model.text = try NostrURI.uri(for: .nevent(pointer))
    let hints = NoteHints(explicit: ["wss://relay.example.com/one"], author: alice.publicKey)
    #expect(opened == [.post(.id(id), hints)])
  }
}
