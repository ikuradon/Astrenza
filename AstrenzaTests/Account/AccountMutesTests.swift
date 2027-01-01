import DebugTimelineWorld
import Foundation
import HomeTimeline
import NostrCrypto
import NostrKit
import SignerCore
import Testing
import TimelineSources

@testable import Astrenza

/// The mutes of an account (docs/spec.md, "Mutes"), from the device, the store and the relays to the rules the timelines
/// apply.
@MainActor @Suite(.hangCap)
struct AccountMutesTests {
  nonisolated static let me = TestSigner(label: "mutes-account")
  static let alice = TestSigner(label: "mutes-alice")

  let backend = FakeBackend()

  func post(_ text: String) -> Event { Self.alice.sign(createdAt: 100, kind: 1, content: text) }

  func muteList(at time: Int64, tags: [NostrKit.Tag], privately: String? = nil) throws -> Event {
    let content = try privately.map(Self.me.encryptedToSelf) ?? ""
    return Self.me.sign(createdAt: time, kind: 10_000, tags: tags, content: content)
  }

  func session() async throws -> (AccountSession, FakeSync) {
    let session = try AccountSession(account: Self.me.publicKey, backend: backend)
    await session.start()
    return (session, try #require(backend.lastSync))
  }

  /// What is muted must not show for a moment at launch: the rules hold both parts before a list gets what it reads. On
  /// a locked device the private part waits for the app to come to the front.
  @Test(arguments: [false, true])
  func bothPartsOfTheListAreReadBeforeTheFirstRows(isLocked: Bool) async throws {
    let keys = LockableKeyStore(locked: isLocked)
    try keys.keep(Self.me.accountKey)
    backend.keys = keys
    let list = try muteList(at: 50, tags: [["word", "public"]], privately: #"[["word","secret"],["other","x"]]"#)
    backend.timelineStore = FixtureEventStore([list])
    let (session, _) = try await session()
    _ = try await session.profileInputs()
    let posts = [post("a public matter"), post("a secret one"), post("neither")]
    let mutes = session.mutes
    #expect(mutes.rules.muted(among: posts) == Set(posts.prefix(isLocked ? 1 : 2).map(\.id)))
    #expect(mutes.isPrivatePartUnread == isLocked)
    guard isLocked else { return }
    keys.unlock()
    await session.writer.appBecameActive()
    #expect(mutes.rules.muted(among: posts) == Set(posts.prefix(2).map(\.id)))
    #expect(!mutes.isPrivatePartUnread)
  }

  @Test func theListIsAskedForAtLaunchAndAtAPull() async throws {
    let store = FixtureEventStore([])
    backend.timelineStore = store
    let (session, sync) = try await session()
    let first = try muteList(at: 50, tags: [["p", Self.alice.publicKey.hex]])
    await sync.setMuteListAnswer { store.add([first]) }
    await sync.finishDiscovery(account: Self.me.publicKey)
    await session.startHome()
    await eventually { session.mutes.isMuted(Self.alice.publicKey) }
    #expect(await sync.muteListQueries.map(\.authors) == [[Self.me.publicKey]])

    var updates = session.mutes.updates().makeAsyncIterator()
    let known = try #require(await updates.next())
    let second = try muteList(at: 60, tags: [])
    await sync.setMuteListAnswer { store.add([second]) }
    session.refreshMutes()
    let newer = try #require(await updates.next())
    #expect(newer.people.isEmpty && newer.version > known.version)
    #expect(await sync.muteListQueries.count == 2)
  }

  /// What one relay sent counts while another one is silent.
  @Test func theListCountsBeforeEveryRelayAnswered() async throws {
    let store = FixtureEventStore([])
    backend.timelineStore = store
    let (session, sync) = try await session()
    let list = try muteList(at: 50, tags: [["p", Self.alice.publicKey.hex]])
    await sync.setMuteListAnswer(telling: [.stored([list])]) { store.add([list]) }
    await sync.finishDiscovery(account: Self.me.publicKey)
    await session.startHome()
    await eventually { session.mutes.isMuted(Self.alice.publicKey) }
  }

  /// A remote signer asks its user, who must not find a question for each time the app came to the front. A list that
  /// arrives meanwhile is asked about next, and what comes for the older one is not used.
  @Test func thePrivatePartIsOneQuestionAtATime() async throws {
    let source = SlowMuteSource()
    source.stored = try muteList(at: 50, tags: [], privately: "[]")
    let mutes = MuteModel(account: Self.me.publicKey, source: source, now: { 1_000 })
    await mutes.load()
    #expect(source.asked == 1 && mutes.isReadingPrivatePart && !mutes.isPrivatePartUnread)
    source.answer(.failure(SignerFailure.unreachable))
    await eventually { mutes.isPrivatePartUnread && !mutes.isReadingPrivatePart }
    // Nobody was asked, so the next look at the app tries again, and only the first one while that waits.
    let first = Task { await mutes.appBecameActive() }
    await eventually { source.asked == 2 }
    let second = Task { await mutes.appBecameActive() }
    let newer = try muteList(at: 60, tags: [["word", "public"]], privately: "[]")
    source.stored = newer
    await mutes.readList(isPull: true)
    #expect(source.asked == 2 && mutes.publicItems.map(\.value) == ["public"])
    source.answer(.success(#"[["word","old"]]"#))
    await eventually { source.asked == 3 }
    #expect(source.content == newer.content && mutes.privateItems.isEmpty && mutes.isReadingPrivatePart)
    source.answer(.success(#"[["word","new"]]"#))
    for front in [first, second] { await front.value }
    #expect(mutes.privateItems.map(\.value) == ["new"] && !mutes.isPrivatePartUnread && source.asked == 3)
  }

  @Test func whatThisDeviceMutesSurvivesARelaunch() async throws {
    let directory = URL.temporaryDirectory.appending(path: "mutes-\(UUID().uuidString)", directoryHint: .isDirectory)
    let suite = "AccountMutesTests-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer {
      try? FileManager.default.removeItem(at: directory)
      defaults.removePersistentDomain(forName: suite)
    }
    func launched(at time: Int64) async throws -> MuteModel {
      let backend = LiveAccountBackend(
        defaults: defaults, directory: directory, caches: directory.appending(path: "caches"))
      backend.currentAccount = Self.me.publicKey
      let source = AccountMutes(account: Self.me.publicKey, backend: backend)
      let mutes = MuteModel(account: Self.me.publicKey, source: source, now: { time })
      await mutes.load()
      return mutes
    }
    let first = try await launched(at: 1_000)
    #expect(try first.mute(.word, "spoiler", for: .forGood))
    #expect(try first.mute(.person, Self.alice.publicKey.hex, for: .day))
    #expect(first.hide(.id(post("hidden").id)))
    let second = try await launched(at: 2_000)
    #expect(second.items == first.items && second.items.count == 3)
    #expect(second.isMuted(Self.alice.publicKey))
    let dayLater = try await launched(at: 1_000 + 86_400)
    #expect(Set(dayLater.items.map(\.kind)) == [.word, .post])
  }

  /// Hidden from the menu of a repost: the row it was tapped on goes, and the post stays hidden at the next launch.
  @Test func aHiddenPostStaysHiddenAfterARelaunch() async throws {
    let theirs = try #require(HomePost(event: post("theirs")))
    let repost = TestSigner(label: "mutes-bob").sign(
      createdAt: 200, kind: 6, tags: [["e", theirs.id.hex]], content: ""
    ).id
    let (session, _) = try await session()
    await session.mutes.load()
    var asked: [TimelineRowAction] = []
    func menu() -> PostMenu {
      PostMenu(post: theirs, row: repost, writer: session.writer, open: nil) { asked.append($0) }
    }
    try #require(menu().more.first?.first).perform()
    #expect(asked == [.hide(theirs.id, row: repost)])
    let (later, _) = try await self.session()
    await later.mutes.load()
    #expect(later.mutes.hiddenPosts == [theirs.name] && later.mutes.rules.posts == [theirs.name])
    let again = try #require(PostMenu(post: theirs, writer: later.writer, open: nil).more.first?.first)
    #expect(again.title == "Show again")
    again.perform()
    #expect(later.mutes.items.isEmpty)
  }

  /// An article is hidden by its address: the list of what is hidden names it as its author wrote it last.
  @Test func aHiddenArticleIsNamedByItsNewestVersion() async throws {
    func article(at time: Int64, _ title: String) -> Event {
      Self.alice.sign(
        createdAt: time, kind: PostKinds.article, tags: [["d", "lamps"], ["title", title]], content: "text")
    }
    let old = article(at: 100, "Old lamps")
    let store = FixtureEventStore([old])
    backend.timelineStore = store
    let (session, _) = try await session()
    await session.mutes.load()
    let shown = try #require(HomePost(event: old))
    try #require(PostMenu(post: shown, writer: session.writer, open: nil).more.first?.first).perform()
    #expect(session.mutes.hiddenPosts == [shown.name])
    store.add([article(at: 200, "New lamps")])
    #expect(await session.writer.hiddenPosts(session.mutes.hiddenPosts)[shown.name]?.text == "New lamps")
  }

  @Test func theMenuMutesOthersOnly() async throws {
    let (session, _) = try await session()
    await session.mutes.load()
    #expect(!session.writer.canWrite)
    func titles(_ event: Event) throws -> [String] {
      let post = try #require(HomePost(event: event))
      return PostMenu(post: post, writer: session.writer, open: nil).whole.joined().map(\.title)
    }
    let own = Self.me.sign(createdAt: 100, kind: 1, content: "mine")
    #expect(try titles(own).allSatisfy { !$0.contains("ute @") })
    #expect(try titles(post("theirs")).last?.hasPrefix("Mute @") == true)
    #expect(try session.mutes.mute(.person, Self.alice.publicKey.hex, for: .week))
    #expect(try titles(post("theirs")).suffix(2).first?.hasPrefix("Unmute @") == true)
  }

  /// The published list is other apps' alone: a mute made here, its pause and its end, and a pause of one of the list
  /// write nothing for a relay, and the list is read as it was.
  @Test func aPauseAndAnEndLeaveThePublishedListAlone() async throws {
    let person = Self.alice.publicKey
    try backend.keys.save(Self.me.accountKey, for: Self.me.publicKey)
    let list = try muteList(at: 50, tags: [["p", person.hex]], privately: #"[["word","secret"]]"#)
    let store = FixtureEventStore([list])
    backend.timelineStore = store
    let (session, sync) = try await session()
    await session.mutes.load()
    func menu() throws -> [PostMenuItem] {
      let post = try #require(HomePost(event: post("theirs")))
      return PostMenu(post: post, writer: session.writer, open: nil).more.last ?? []
    }
    let pause = try #require(try menu().last)
    #expect(pause.title == "Pause the mute")
    pause.perform()
    #expect(!session.mutes.isMuted(person) && session.mutes.isPaused(MuteItem(kind: .person, value: person.hex)))
    let secret = MuteItem(kind: .word, value: "secret")
    session.mutes.pause(secret)
    #expect(session.mutes.rules.muted(among: [post("a secret")]).isEmpty)
    let again = try #require(try menu().last)
    #expect(again.title.hasSuffix(" again"))
    again.perform()
    session.mutes.resume(secret)
    #expect(session.mutes.isMuted(person) && session.mutes.items.isEmpty)
    #expect(await sync.published.isEmpty)
    #expect(try store.events(matching: Filter(authors: [Self.me.publicKey], kinds: [10_000])) == [list])
  }

  @Test func aPersonTheListMutesIsNotUnmutedHere() async throws {
    let person = Self.alice.publicKey
    backend.timelineStore = FixtureEventStore([try muteList(at: 50, tags: [["p", person.hex]])])
    let (session, _) = try await session()
    let mutes = session.mutes
    await mutes.load()
    #expect(try mutes.mute(.person, person.hex, for: .week))
    mutes.unmute(person, name: "alice")
    #expect(mutes.items.isEmpty && mutes.isMuted(person))
    #expect(mutes.notice?.person == person)
  }

  @Test func aMuteThatCannotBeSavedIsToldAndNotKept() async throws {
    let (session, _) = try await session()
    await session.mutes.load()
    backend.failMutes = true
    #expect(try !session.mutes.mute(.word, "spoiler", for: .forGood))
    #expect(session.mutes.couldNotSave && session.mutes.items.isEmpty)
  }
}

/// A mute list whose private part is read when the test says so, as by a remote signer.
@MainActor
private final class SlowMuteSource: MuteSource {
  var stored: Event?
  private(set) var asked = 0
  /// What it was asked to decrypt last.
  private(set) var content: String?
  private var waiting: CheckedContinuation<String?, any Error>?

  func items() async throws -> Data? { nil }
  func save(_ items: Data) throws {}
  func list() async throws -> Event? { stored }

  func decrypt(_ content: String) async throws -> String? {
    asked += 1
    self.content = content
    return try await withCheckedThrowingContinuation { waiting = $0 }
  }

  func answer(_ result: Result<String?, any Error>) {
    let asker = waiting
    waiting = nil
    asker?.resume(with: result)
  }
}
