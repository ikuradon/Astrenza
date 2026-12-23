import DebugTimelineWorld
import Foundation
import HomeTimeline
import NostrCrypto
import NostrKit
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

  @Test func whatThisDeviceMutesSurvivesARelaunch() async throws {
    let directory = URL.temporaryDirectory.appending(path: "mutes-\(UUID().uuidString)", directoryHint: .isDirectory)
    let suite = "AccountMutesTests-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer {
      try? FileManager.default.removeItem(at: directory)
      defaults.removePersistentDomain(forName: suite)
    }
    func launched(at time: Int64) async throws -> MuteModel {
      let backend = LiveAccountBackend(defaults: defaults, directory: directory)
      backend.currentAccount = Self.me.publicKey
      let source = AccountMutes(account: Self.me.publicKey, backend: backend)
      let mutes = MuteModel(account: Self.me.publicKey, source: source, now: { time })
      await mutes.load()
      return mutes
    }
    let first = try await launched(at: 1_000)
    #expect(try first.mute(.word, "spoiler", for: .forGood))
    #expect(try first.mute(.person, Self.alice.publicKey.hex, for: .day))
    let second = try await launched(at: 2_000)
    #expect(second.items == first.items && second.items.count == 2)
    #expect(second.isMuted(Self.alice.publicKey))
    let dayLater = try await launched(at: 1_000 + 86_400)
    #expect(dayLater.items == [MuteItem(kind: .word, value: "spoiler")])
  }

  @Test func theMenuMutesOthersOnly() async throws {
    let (session, _) = try await session()
    await session.mutes.load()
    #expect(!session.writer.canWrite)
    func titles(_ event: Event) throws -> [String] {
      let post = try #require(HomePost(event: event))
      return PostMenuItem.groups(for: post, writer: session.writer).joined().map(\.title)
    }
    let own = Self.me.sign(createdAt: 100, kind: 1, content: "mine")
    #expect(try titles(own).allSatisfy { !$0.contains("ute @") })
    #expect(try titles(post("theirs")).last?.hasPrefix("Mute @") == true)
    #expect(try session.mutes.mute(.person, Self.alice.publicKey.hex, for: .week))
    #expect(try titles(post("theirs")).last?.hasPrefix("Unmute @") == true)
  }

  @Test func aPersonTheListMutesIsNotUnmutedHere() async throws {
    let person = Self.alice.publicKey
    backend.timelineStore = FixtureEventStore([try muteList(at: 50, tags: [["p", person.hex]])])
    let (session, _) = try await session()
    let mutes = session.mutes
    await mutes.load()
    #expect(try mutes.mute(.person, person.hex, for: .week))
    mutes.tapped(person, name: "alice")
    #expect(mutes.items.isEmpty && mutes.isMuted(person))
    #expect(mutes.question?.isListed == true)
  }

  @Test func aMuteThatCannotBeSavedIsToldAndNotKept() async throws {
    let (session, _) = try await session()
    await session.mutes.load()
    backend.failMutes = true
    #expect(try !session.mutes.mute(.word, "spoiler", for: .forGood))
    #expect(session.mutes.couldNotSave && session.mutes.items.isEmpty)
  }
}
