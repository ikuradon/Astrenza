import DebugTimelineWorld
import NostrKit
import Sync
import SyncCore
import Testing

@testable import Astrenza
@testable import TimelineSources

/// Several accounts on one device: switching, adding and removing. An account has one sync at a time, whatever is tapped.
@MainActor @Suite(.hangCap)
struct AppModelAccountsTests {
  static let alice = TestSigner(label: "accounts-alice")
  static let notes = [100, 200, 300].map { alice.sign(createdAt: $0, kind: 1, content: "note \($0)") }

  let first = FixtureData.key(201)
  /// The one whose private key is known.
  let second = FixtureData.writerKey.publicKey
  let third = FixtureData.key(203)
  let backend = AccountsBackend(author: alice.publicKey)

  init() {
    backend.base.timelineStore = RecordingStore(Self.notes)
    backend.base.accounts = [first, second, third]
    backend.currentAccount = first
  }

  /// The app with the first account shown and the others' senders running.
  private func launched() async -> AppModel {
    let model = AppModel(backend: backend)
    await model.launch()
    await eventually { backend.events[second]?.last == .sends && backend.events[third]?.last == .sends }
    return model
  }

  /// Runs Home of the account shown, as its view does.
  private func home(of model: AppModel) async throws -> HomeTimelineSource {
    let tabs = try #require(model.tabs)
    tabs.home.startFrames = { _ in }
    let run = HomeRunDriver(tabs: tabs)
    await eventually { tabs.home.source != nil }
    run.stop()
    return try #require(tabs.home.source)
  }

  private func place(_ note: Int, _ offset: Double) -> TimelineAnchor {
    TimelineAnchor(rowID: HomeTimelineSource.rowID(Self.notes[note].id), offset: offset)
  }

  // MARK: Switching

  @Test func eachAccountComesBackToItsOwnPlace() async throws {
    let model = await launched()
    let left = try #require(model.tabs)
    try await home(of: model).readingAnchor = place(1, -12)
    await model.switchTo(second)
    #expect(model.tabs?.session.account == second && backend.currentAccount == second)
    // The view of the account left goes only now, and its list may have moved.
    left.home.source?.readingAnchor = place(0, 0)
    left.homeDisappeared()
    let other = try await home(of: model)
    #expect(other.pendingRestore == nil)
    other.readingAnchor = place(2, -5)
    await model.switchTo(first)
    #expect(try await home(of: model).pendingRestore == place(1, -12))
    // Back at once, before the other one showed anything.
    await model.switchTo(second)
    await model.switchTo(first)
    #expect(try await home(of: model).pendingRestore == place(1, -12))
    await model.switchTo(second)
    #expect(try await home(of: model).pendingRestore == place(2, -5))
    #expect(backend.doubled.isEmpty)
  }

  @Test func theAccountTappedLastIsTheOneShown() async throws {
    let model = await launched()
    backend.holdsStops = second
    let tap = Task { await model.switchTo(second) }
    await eventually { !backend.heldStops.isEmpty }
    #expect(model.tabs?.session.account == first && model.changing == second)
    let later = Task { await model.switchTo(third) }
    // It was tapped by the time this goes on.
    await Task.yield()
    backend.releaseStops()
    for tap in [tap, later] { await tap.value }
    #expect(model.tabs?.session.account == third && model.changing == nil)
    // The one given up goes on sending.
    await eventually { backend.events[second] == [.made, .sends, .stopped, .made, .sends] }
    #expect(backend.doubled.isEmpty)
  }

  @Test func anAccountIsStoppedBeforeItSendsAndItsSenderBeforeItOpens() async throws {
    let model = await launched()
    await model.switchTo(second)
    #expect(backend.events[second] == [.made, .sends, .stopped, .made])
    await eventually { backend.events[first] == [.made, .stopped, .made, .sends] }
    await model.switchTo(first)
    #expect(backend.events[first] == [.made, .stopped, .made, .sends, .stopped, .made])
    #expect(backend.doubled.isEmpty)
  }

  /// An account left while its sync takes long to stop, as during a change of a follow, holds nobody up.
  @Test func theNextAccountShowsBeforeTheOneLeftHasStopped() async throws {
    let model = await launched()
    backend.holdsStops = first
    await model.switchTo(second)
    #expect(model.tabs?.session.account == second)
    await eventually { !backend.heldStops.isEmpty }
    let back = Task { await model.switchTo(first) }
    await eventually { model.changing == first }
    #expect(model.tabs?.session.account == second)
    backend.releaseStops()
    await back.value
    #expect(model.tabs?.session.account == first)
    #expect(backend.doubled.isEmpty)
  }

  /// Its screens are gone, so nothing else could say it.
  @Test func aTapThatFailsAfterItsAccountWasLeftIsTold() async throws {
    try backend.base.keys.save(FixtureData.writerKey, for: second)
    let model = await launched()
    await model.switchTo(second)
    let writer = try #require(model.tabs?.session.writer)
    await eventually { model.tabs?.session.homeStarts == 1 }
    let follow = Task { await writer.setFollowing(Self.alice.publicKey, true) }
    await eventually { backend.heldFollows != nil }
    await model.switchTo(first)
    #expect(model.tabs?.session.account == first && model.problem == nil)
    backend.releaseFollows()
    await follow.value
    await eventually { model.problem != nil }
    let name = try #require(model.accounts.first { $0.account == second }).title
    #expect(model.problem == .notDone(.newestUnknown(.follows, silent: []), account: name))
  }

  // MARK: Adding

  /// Looked up or cancelled a second time, it would run two syncs or lose the store it runs on.
  @Test func aConfirmedAccountWaitsForTheChangeBeforeItAndCannotBeCancelled() async throws {
    let model = await launched()
    backend.holdsStops = first
    await model.switchTo(second)
    let back = Task { await model.switchTo(first) }
    await eventually { model.changing == first }
    let new = FixtureData.key(204)
    model.add()
    model.entry.text = try NIP19Entity.npub(new).bech32()
    await model.entry.lookUp()
    await eventually { if case .found = model.entry.status { true } else { false } }
    let confirmation = Task { await model.entry.confirm() }
    await eventually { model.entry.status == .opening }
    #expect(!model.entry.canLookUp)
    model.cancelAdding()
    #expect(model.isAdding && model.entry.isOpening)
    backend.releaseStops()
    await back.value
    await confirmation.value
    #expect(model.tabs?.session.account == new && !model.isAdding && model.entry.status == .editing)
    #expect(backend.base.discarded.isEmpty && backend.doubled.isEmpty)
  }

  @Test func aKeyForAnAccountRemovedMeanwhileIsNotSavedForNobody() async throws {
    let model = await launched()
    model.add()
    model.entry.text = FixtureData.writerNsec
    await model.entry.lookUp()
    await model.remove(second)
    await model.entry.confirm()
    #expect(try !backend.base.keys.hasKey(for: second))
    // It is looked up as a new one, with its key.
    #expect(model.isAdding && model.entry.credential?.account == second)
    await eventually { if case .found = model.entry.status { true } else { false } }
    await model.entry.confirm()
    #expect(model.tabs?.session.account == second && model.tabs?.session.writer.canWrite == true)
    #expect(backend.doubled.isEmpty)
  }

  @Test func addingLeavesTheAccountShownAloneUntilItIsConfirmed() async throws {
    let model = await launched()
    let shown = try #require(model.tabs)
    let new = FixtureData.key(204)
    model.add()
    model.entry.text = try NIP19Entity.npub(new).bech32()
    await model.entry.lookUp()
    #expect(backend.events[new] == [.made])
    model.cancelAdding()
    await eventually { backend.base.discarded == [new] }
    #expect(backend.events[new] == [.made, .stopped])
    #expect(!model.isAdding && model.entry.text.isEmpty)
    #expect(model.tabs === shown && backend.events[first] == [.made])

    model.add()
    model.entry.text = try NIP19Entity.npub(new).bech32()
    await model.entry.lookUp()
    await eventually { if case .found = model.entry.status { true } else { false } }
    await model.entry.confirm()
    #expect(model.tabs?.session.account == new && !model.isAdding)
    #expect(backend.accounts == [first, second, third, new] && model.accounts.map(\.account) == backend.accounts)
    #expect(backend.doubled.isEmpty)
  }

  /// Looking it up would run a second sync on its store.
  @Test(arguments: [true, false])
  func anAccountOfThisDeviceIsOpenedWithTheKeyEntered(isShown: Bool) async throws {
    let model = await launched()
    if isShown { await model.switchTo(second) }
    let shown = model.tabs
    let before = backend.events[second]
    model.add()
    model.entry.text = FixtureData.writerNsec
    await model.entry.lookUp()
    #expect(model.entry.status == .listed(AccountListEntry(account: second)))
    #expect(backend.events[second] == before)
    await model.entry.confirm()
    #expect(!model.isAdding && model.tabs?.session.account == second)
    #expect(model.tabs?.session.writer.canWrite == true)
    #expect((model.tabs === shown) == isShown)
    #expect(backend.doubled.isEmpty)
  }

  // MARK: Removing

  @Test func removingTheAccountShownOpensTheNextUntilNoneIsLeft() async throws {
    let model = await launched()
    await model.remove(third)
    #expect(model.tabs?.session.account == first && model.accounts.map(\.account) == [first, second])
    await model.remove(first)
    #expect(model.tabs?.session.account == second && backend.currentAccount == second)
    #expect(backend.events[first] == [.made, .stopped])
    await model.remove(second)
    #expect(model.tabs == nil && backend.currentAccount == nil && model.accounts.isEmpty)
    #expect(backend.base.removed == [third, first, second])
    #expect(backend.events[third] == [.made, .sends, .stopped] && backend.doubled.isEmpty)
  }

  /// Until the next one can open, the screens shown keep their store.
  @Test func theAccountShownIsRemovedOnceTheNextIsFree() async throws {
    let model = await launched()
    backend.holdsStops = first
    await model.switchTo(third)
    await eventually { !backend.heldStops.isEmpty }
    let removal = Task { await model.remove(third) }
    await eventually { model.changing == third }
    #expect(model.tabs?.session.account == third && backend.base.removed.isEmpty)
    backend.releaseStops()
    await removal.value
    #expect(model.tabs?.session.account == first && backend.base.removed == [third])
    #expect(backend.doubled.isEmpty)
  }

  @Test func aRemovalTheKeychainRefusesKeepsEverything() async throws {
    backend.base.keys = LockableKeyStore(locked: true)
    let model = await launched()
    try await home(of: model).readingAnchor = place(1, -12)
    await model.remove(first)
    #expect(model.problem == .keyNotRemoved)
    #expect(model.tabs?.session.account == first)
    #expect(backend.currentAccount == first && backend.accounts == [first, second, third])
    #expect(try await home(of: model).pendingRestore == place(1, -12))
    await model.remove(second)
    #expect(model.accounts.map(\.account) == [first, second, third])
    #expect(backend.base.removed.isEmpty && backend.doubled.isEmpty)
  }

  @Test func theQuestionBeforeARemovalNamesWhatIsLost() async throws {
    let model = await launched()
    #expect(!AccountListEntry(account: first).removalWarning.contains("Lost with it"))
    #expect(AccountListEntry(account: first, canWrite: true).removalWarning.hasPrefix("Its key, posts, messages"))
    #expect(AccountListEntry(account: first).removalWarning.hasPrefix("Its posts, drafts"), "a read-only account")
    backend.base.entries[second] = AccountListEntry(account: second, waiting: 1, failed: 2, drafts: 1)
    await model.askToRemove(second)
    #expect(try #require(model.removing).removalWarning.contains("3 unsent posts and 1 draft"))
  }
}
