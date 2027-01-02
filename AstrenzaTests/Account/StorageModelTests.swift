import Compose
import DebugTimelineWorld
import Foundation
import NostrCrypto
import NostrKit
import Pictures
import Store
import StoreCore
import Synchronization
import Testing

@testable import Astrenza
@testable import TimelineSources

/// The storage page's clean-up over two accounts, one of them shown (docs/spec.md, "Storage"). What a step may delete of
/// a store is the package's business (`CleanUpTests`).
@MainActor @Suite(.hangCap)
struct StorageModelTests {
  private static let now: Int64 = 1_800_000_000
  private static let day: Int64 = 86_400

  let shown = FixtureData.key(201)
  let other = FixtureData.key(202)
  let alice = TestSigner(label: "storage-alice")
  let backend: AccountsBackend

  init() throws {
    backend = AccountsBackend(author: alice.publicKey)
    backend.base.accounts = [shown, other]
    backend.currentAccount = shown
    backend.stores = [shown: try GRDBStore(), other: try GRDBStore()]
  }

  /// `opensHome`: no view shows Home's list here, so its wait for the first posts is ended.
  private func launched(opensHome: Bool = true) async -> AppModel {
    let app = AppModel(backend: backend)
    app.storage.now = { Date(timeIntervalSince1970: TimeInterval(Self.now)) }
    app.storage.patience = .zero
    await app.launch()
    if opensHome { app.tabs?.session.homeFirst.end() }
    return app
  }

  private func note(_ number: Int64, daysAgo: Int64, kind: Int = 1) -> Event {
    alice.sign(createdAt: Self.now - daysAgo * Self.day + number, kind: kind, content: "\(number)")
  }

  private func add(_ events: [Event], to account: PublicKey) throws {
    let store = try #require(backend.stores[account])
    _ = try store.insert(events.map { try #require(VerifiedEvent(verifying: $0)) }, from: nil)
  }

  private func kept(by account: PublicKey) throws -> Set<EventID> {
    Set(try #require(backend.stores[account]).events(matching: Filter()).map(\.id))
  }

  /// Nothing goes for its age before the user heard how much it is. Then it goes from the account shown, through its
  /// sync, and from the other one.
  @Test func oldPostsGoFromEveryAccountOnceTheUserHeardHowMany() async throws {
    let (old, new) = (note(1, daysAgo: 40), note(2, daysAgo: 2))
    let profile = note(3, daysAgo: 400, kind: 0)
    for account in [shown, other] { try add([old, new, profile], to: account) }
    let app = await launched()
    let storage = app.storage
    await storage.keepPosts(days: 30)
    let question = try #require(storage.question)
    #expect(question.days == 30 && question.count == 2 && question.bytes > 0)
    #expect(storage.limits.postDays == 0 && backend.storageLimits.postDays == 0)
    for account in [shown, other] { #expect(try kept(by: account) == [old.id, new.id, profile.id]) }

    await storage.delete(question)
    for account in [shown, other] { #expect(try kept(by: account) == [new.id, profile.id]) }
    #expect(backend.storageLimits.postDays == 30 && storage.work == nil)
    #expect(storage.outcome?.deleted == 2 && storage.outcome?.isIncomplete == false)
    #expect(backend.doubled.isEmpty, "two syncs of one account ran at once")
  }

  /// The app is left after the first step of the daily clean-up: that step stays done, and the next clean-up deletes the
  /// rest instead of waiting a day.
  @Test func aCleanUpBrokenOffGoesOnTheNextTime() async throws {
    backend.storageLimits.postDays = 30
    try add((0..<700).map { note($0, daysAgo: 40) } + [note(1, daysAgo: 2)], to: shown)
    let app = await launched()
    var cleaning: Task<Void, Never>?
    backend.stepped = { cleaning?.cancel() }
    cleaning = Task { await app.storage.cleanUpDaily() }
    await cleaning?.value
    #expect(try kept(by: shown).count == 201)
    #expect(backend.storageLimits.cleanedAt == nil && app.storage.work == nil)

    backend.stepped = {}
    await app.storage.cleanUpDaily()
    #expect(try kept(by: shown).count == 1)
    #expect(backend.storageLimits.cleanedAt != nil)
  }

  /// The app is left while the clean-up waits behind a switch of accounts: nothing is deleted once that is done.
  @Test func aCleanUpBrokenOffBehindASwitchDeletesNothing() async throws {
    backend.storageLimits.postDays = 30
    let old = note(1, daysAgo: 40)
    try add([old, note(2, daysAgo: 2)], to: other)
    let app = await launched()
    let (gate, opens) = AsyncStream.makeStream(of: Void.self)
    var isSwitching = false
    let switching = Task {
      await app.change {
        isSwitching = true
        for await _ in gate {}
      }
    }
    await eventually { isSwitching }
    let held = app.lastChange
    let cleaning = Task { await app.storage.cleanUpDaily() }
    await eventually { app.lastChange != held }
    cleaning.cancel()
    opens.finish()
    await switching.value
    await cleaning.value
    #expect(try kept(by: other).contains(old.id))
    await app.storage.cleanUpDaily()
    #expect(try !kept(by: other).contains(old.id))
  }

  /// Its steps take the store from Home, which needs it for its first posts.
  @Test func theDailyCleanUpWaitsForHomesFirstPosts() async throws {
    backend.storageLimits.postDays = 30
    let (old, new) = (note(1, daysAgo: 40), note(2, daysAgo: 2))
    for account in [shown, other] { try add([old, new], to: account) }
    let app = await launched(opensHome: false)
    let session = try #require(app.tabs).session
    // The account's own likes, and the look for follows made elsewhere.
    await eventually { session.homeFirst.waiting.count == 2 }
    let cleaning = Task { await app.storage.cleanUpDaily() }
    await eventually { session.homeFirst.waiting.count == 3 }
    for account in [shown, other] { #expect(try kept(by: account) == [old.id, new.id]) }
    session.homeFirst.end()
    await cleaning.value
    for account in [shown, other] { #expect(try kept(by: account) == [new.id]) }
  }

  /// The daily clean-up does not begin under the question, whose answer would then do nothing.
  @Test func theAnswerCountsWhenTheDailyCleanUpIsDue() async throws {
    backend.storageLimits.postDays = 90
    let (old, new) = (note(1, daysAgo: 40), note(2, daysAgo: 2))
    try add([old, new], to: shown)
    let storage = await launched().storage
    await storage.keepPosts(days: 30)
    let question = try #require(storage.question)
    await storage.cleanUpDaily()
    #expect(backend.storageLimits.cleanedAt == nil)
    await storage.delete(question)
    #expect(try kept(by: shown) == [new.id] && backend.storageLimits.postDays == 30)
  }

  /// What its author gave an end (NIP-40) goes once that has passed, from every account, also when posts are kept for
  /// ever.
  @Test func theDailyCleanUpDropsWhatHasEnded() async throws {
    let time = Mutex(Self.now)
    for account in [shown, other] { backend.stores[account] = try GRDBStore(now: { time.withLock(\.self) }) }
    let live = alice.sign(
      createdAt: Self.now, kind: 1, tags: [["expiration", "\(Self.now + 60)"]], content: "live for a minute")
    for account in [shown, other] { try add([live, note(1, daysAgo: 400)], to: account) }
    time.withLock { $0 += 61 }
    let storage = await launched().storage
    await storage.cleanUpDaily()
    #expect(storage.limits.postDays == 0)
    for account in [shown, other] {
      let store = try #require(backend.stores[account])
      #expect(try store.event(id: live.id) == nil && kept(by: account) == [note(1, daysAgo: 400).id])
    }
  }

  /// What an open screen shows stays past its end too: Home's row and the post a page is of, which would turn into one
  /// that cannot be found. It goes once nothing shows it.
  @Test func whatHasEndedStaysWhileAScreenShowsIt() async throws {
    let time = Mutex(Self.now)
    let store = try GRDBStore(now: { time.withLock(\.self) })
    (backend.stores[shown], backend.base.timelineStore) = (store, store)
    let bob = TestSigner(label: "storage-bob")
    func live(_ number: Int64, by author: TestSigner) -> Event {
      let tags: [NostrKit.Tag] = [["expiration", "\(Self.now + 60)"]]
      return author.sign(createdAt: Self.now - number, kind: 1, tags: tags, content: "live \(number)")
    }
    let (homes, opened, unseen) = (live(1, by: alice), live(2, by: bob), live(3, by: bob))
    try add([homes, opened, unseen], to: shown)
    let app = await launched()
    let tabs = try #require(app.tabs)
    await eventually { tabs.session.homeStarts == 1 }
    let runs = [Task { await tabs.runHome() }, Task { await tabs.runPushed() }]
    defer { for run in runs { run.cancel() } }
    tabs.open(post: opened.id, on: .home)
    await eventually { tabs.home.source?.materializer.post(homes.id) != nil && tabs.heldPosts.contains(opened.id) }
    time.withLock { $0 += 61 }
    await app.storage.cleanUpDaily()
    #expect(try [homes, opened, unseen].map { try store.event(id: $0.id) != nil } == [true, true, false])

    await app.switchTo(other)
    app.tabs?.session.homeFirst.end()
    await app.storage.freeUpSpace()
    #expect(try [homes, opened].allSatisfy { try store.event(id: $0.id) == nil })
  }

  /// Months ahead, the clock makes every post old. The newest one stored says better.
  @Test func aClockSetFarAheadDeletesOnlyWhatIsOld() async throws {
    backend.storageLimits.postDays = 30
    let (old, recent, new) = (note(1, daysAgo: 40), note(2, daysAgo: 20), note(3, daysAgo: 0))
    try add([old, recent, new], to: shown)
    let storage = await launched().storage
    storage.now = { Date(timeIntervalSince1970: TimeInterval(Self.now + 200 * Self.day)) }
    await storage.read()
    #expect(storage.old.posts == 1)
    await storage.cleanUpDaily()
    #expect(try kept(by: shown) == [recent.id, new.id])
    #expect(storage.old.isEmpty, "the page says what is left")
  }

  /// A post gone from the store under an open list would take its row with it, and the post being read would move.
  @Test func whatTheOpenScreensShowStays() async throws {
    let (homes, opened) = (note(1, daysAgo: 50), note(2, daysAgo: 300))
    let repost = alice.sign(
      createdAt: opened.createdAt + 1, kind: 6, tags: [["e", opened.id.hex], ["p", alice.publicKey.hex]], content: "")
    backend.base.timelineStore = RecordingStore([homes, opened, repost])
    let app = await launched()
    let tabs = try #require(app.tabs)
    await eventually { tabs.session.homeStarts == 1 }
    let runs = [Task { await tabs.runHome() }, Task { await tabs.runPushed() }]
    defer { for run in runs { run.cancel() } }
    // Its page is of the post it reposts, and is found again by the repost.
    tabs.open(post: repost.id, on: .home)
    await eventually { tabs.home.source?.materializer.post(homes.id) != nil && tabs.heldPosts.contains(opened.id) }
    let drafts: Set<EventID> = [note(3, daysAgo: 300).id]
    let policy = await tabs.retentionPolicy(before: Self.now, keeping: drafts, from: .min)
    #expect(policy.keptEvents.isSuperset(of: drafts.union([opened.id, repost.id])))
    #expect(try #require(policy.shownDownTo) <= homes.createdAt)
  }

  /// The store knows a draft by its text, and this one has none.
  @Test func thePostADraftWithOnlyAPictureAnswersStays() async throws {
    let folder = URL.temporaryDirectory.appending(path: "StorageModelTests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let answered = note(1, daysAgo: 40).id
    let picture = try FixturePictures.pick(1).get()
    let files = DraftPictureFiles(directory: folder)
    try files.write(picture, at: .reply(to: answered))
    try files.save([DraftPicture(picture)], at: .reply(to: answered))
    let storage = AccountStorage(store: try GRDBStore(), files: [folder], draftPictures: folder)
    #expect(await storage.draftTargets() == [answered])
    #expect(try #require(await storage.use(nil)).files >= Int64(picture.file.count))
  }

  /// On a full device a draft is only in the memory of the app, and the store does not know what it answers. The post
  /// stays also when the account is not shown any more.
  @Test func thePostAnUnsavedDraftAnswersStays() async throws {
    backend.storageLimits.postDays = 30
    let app = await launched()
    let tabs = try #require(app.tabs)
    let (answered, writer) = (note(1, daysAgo: 40).id, tabs.session.writer)
    backend.base.texts.setRoom(0)
    writer.saveDraft("not saved", at: .reply(to: answered))
    await writer.drafts.written()
    let policy = await tabs.retentionPolicy(before: Self.now, keeping: [], from: .min)
    #expect(writer.drafts.isRefused() && policy.keptEvents.contains(answered))

    let new = note(2, daysAgo: 2)
    try add([note(1, daysAgo: 40), note(3, daysAgo: 40), new], to: shown)
    await app.switchTo(other)
    app.tabs?.session.homeFirst.end()
    await app.storage.cleanUpDaily()
    #expect(try kept(by: shown) == [answered, new.id])
  }
}
