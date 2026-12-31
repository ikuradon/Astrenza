import AccountKeys
import Compose
import Foundation
import NostrCrypto
import NostrKit
import NostrTestSupport
import Store
import StoreCore
import Testing

@testable import DirectMessages

private typealias Bed = BoxBed

struct MessageBoxTests {
  private let start = BoxBed.start

  @Test func messagesShowByConversationAndTheNextLaunchNeedsNoKeyForThem() async throws {
    let bed = try await Bed()
    try await bed.receive("first", at: start + 10)
    try await bed.receive("second", at: start + 20)
    try await bed.receive("to both", from: Bed.bob, to: [Bed.me, Bed.alice], at: start + 15)
    try bed.insert([try Bed.alice.oldMessage("older app", to: Bed.me.publicKey, createdAt: start + 5)])
    bed.clock.set(start + 100)
    try await bed.openAll()

    for box in [bed, try await bed.relaunched()] {
      let summaries = await box.box.summaries(without: [])
      #expect(
        summaries.map(\.conversation) == [Bed.conversation(Bed.alice), Bed.conversation(Bed.alice, Bed.bob)])
      #expect(summaries.map(\.last.text) == ["second", "to both"])
      #expect(try await box.texts(Bed.conversation(Bed.alice)) == ["older app", "first", "second"])
      let newest = try await box.box.messages(of: Bed.conversation(Bed.alice), newest: 2, without: [])
      #expect(newest.messages.map(\.text) == ["first", "second"] && newest.hasOlder)
    }
    #expect(try bed.store.unopenedMessages(account: Bed.me.publicKey, limit: 10).isEmpty)
  }

  /// The file gives away neither a text nor who the account writes with.
  @Test func nothingDecryptedIsReadableInTheStore() async throws {
    let path = FileManager.default.temporaryDirectory.appending(path: "messages-\(UUID().uuidString).sqlite")
      .path(percentEncoded: false)
    defer { try? FileManager.default.removeItem(atPath: path) }
    let bed = try await Bed(store: try GRDBStore(path: path))
    try await bed.receive("a secret word", at: start + 10)
    try await bed.openAll()
    try await bed.box.saveDraft("a half answer", of: Bed.conversation(Bed.alice))
    try bed.store.close()
    let file = try Data(contentsOf: URL(filePath: path))
    for text in ["secret", "half answer", Bed.alice.publicKey.hex] { #expect(file.range(of: Data(text.utf8)) == nil) }
    #expect(file.range(of: Data(Bed.me.publicKey.hex.utf8)) != nil, "this looked at the wrong bytes")
  }

  /// What a notification is made of: by whom something new came, but not the account itself or somebody muted, and only
  /// the event it came in. A stranger's is a request.
  @Test func whatIsNewIsTheLastOfEachPerson() async throws {
    let bed = try await Bed()
    try await bed.receive("to alice", from: Bed.me, to: [Bed.alice], at: start + 5)
    try await bed.receive("first", at: start + 10)
    let last = try await bed.receive("second", at: start + 20)
    let stranger = try await bed.receive("hello", from: Bed.bob, at: start + 15)
    bed.clock.set(start + 100)
    try await bed.openAll()
    let summaries = await bed.box.summaries(without: [])
    #expect(summaries.flatMap(\.new).map(\.event) == [last.id, stranger.id])
    #expect(summaries.map { $0.isRequest(to: Bed.me.publicKey, following: []) } == [false, true])
    #expect(summaries.map { $0.isRequest(to: Bed.me.publicKey, following: [Bed.bob.publicKey]) } == [false, false])
    #expect(await bed.box.summaries(without: [Bed.bob.publicKey]).flatMap(\.new).map(\.event) == [last.id])
    // The account answered, perhaps on another device.
    try await bed.receive("an answer", from: Bed.me, to: [Bed.alice], at: start + 30)
    try await bed.openAll()
    #expect(await bed.box.summaries(without: [Bed.bob.publicKey]).flatMap(\.new) == [])
  }

  /// A device that lost the vault's key opens everything again from the events.
  @Test func withoutItsVaultTheMessagesAreOpenedAgain() async throws {
    let bed = try await Bed()
    try await bed.receive("kept", at: start + 10)
    try await bed.openAll()
    let again = try await bed.relaunched(vaults: InMemoryVaultStore())
    #expect(await again.box.summaries(without: []).isEmpty)
    try await again.openAll()
    #expect(try await again.texts(Bed.conversation(Bed.alice)) == ["kept"])
  }

  @Test func whatIsForgedOrDamagedIsLeftOutAndCounted() async throws {
    let bed = try await Bed()
    let forged = try await Bed.wrap(try Bed.message("forged", at: start), sealedBy: Bed.bob, at: start)
    let damaged = Bed.alice.sign(
      createdAt: start, kind: 1059, tags: [["p", Bed.me.publicKey.hex]], content: "damaged")
    // A wrap the account made for somebody else is not looked at: it cannot be opened, and nothing is wrong with it.
    let own = Bed.alice.sign(createdAt: start, kind: 1059, tags: [["p", Bed.bob.publicKey.hex]], content: "for bob")
    try bed.insert([forged, damaged, own])
    try await bed.receive("real", at: start + 1)
    try await bed.openAll()
    #expect(try await bed.texts(Bed.conversation(Bed.alice)) == ["real"])
    #expect(await bed.box.summaries(without: []).count == 1)
    #expect(try bed.box.problems() == [.wrongSender: 1, .unreadable: 1])
  }

  private struct Locked: Error {}

  private struct AskedTooEarly: AccountSigner {
    var publicKey: PublicKey { BoxBed.me.publicKey }
    func sign(_ draft: EventDraft) async throws -> Event { throw Locked() }
    func decryptOwn(_ payload: String) async throws -> String { throw Locked() }
    func encrypt(_ text: String, to person: PublicKey) async throws -> String { throw Locked() }
    func decrypt(_ payload: String, from person: PublicKey) async throws -> String { throw Locked() }
  }

  @Test func aKeyThatCannotBeAskedCostsNoMessage() async throws {
    let bed = try await Bed()
    try await bed.receive("later", at: start + 10)
    await #expect(throws: Locked.self) { try await bed.box.openNext(by: AskedTooEarly()) }
    #expect(try bed.box.problems().isEmpty)
    try await bed.openAll()
    #expect(try await bed.texts(Bed.conversation(Bed.alice)) == ["later"])
  }

  /// Thousands of a stranger's wraps are opened a few at a time, and what is newest never waits behind them.
  @Test func theNewestIsOpenedFirstAndOnlySoManyAtOnce() async throws {
    let bed = try await Bed()
    let flood = (0..<30).map {
      Bed.bob.sign(createdAt: start - 200_000 - $0, kind: 1059, tags: [["p", Bed.me.publicKey.hex]], content: "x")
    }
    try bed.insert(flood)
    try await bed.receive("new", at: start + 10)
    #expect(try await bed.box.openNext(5, by: Bed.me) == 5)
    #expect(try await bed.texts(Bed.conversation(Bed.alice)) == ["new"])
    #expect(try bed.box.problems() == [.unreadable: 4])
  }

  @Test func onlyWhatCameSinceAndIsNotAnsweredOrOnScreenIsUnread() async throws {
    let bed = try await Bed()
    let withAlice = Bed.conversation(Bed.alice)
    let withBob = Bed.conversation(Bed.bob)
    func unread(_ box: MessageBox) async -> Set<Conversation> {
      Set(await box.summaries(without: []).filter(\.isUnread).map(\.conversation))
    }
    try await bed.receive("before the account came to this device", at: start - 10)
    try await bed.openAll()
    #expect(await unread(bed.box).isEmpty)

    bed.clock.set(start + 100)
    try await bed.receive("new", at: start + 10)
    try await bed.receive("hello", from: Bed.bob, at: start + 12)
    try await bed.openAll()
    #expect(await unread(bed.box) == [withAlice, withBob])

    // Answered with another device: the copy comes back from the account's own relays.
    try await bed.receive("answer", from: Bed.me, to: [Bed.bob], at: start + 20)
    try await bed.receive("came late", from: Bed.bob, at: start + 15)
    try await bed.openAll()
    #expect(await unread(bed.box) == [withAlice])
    let answered = await bed.box.summaries(without: []).filter { $0.writers.contains(Bed.me.publicKey) }
    #expect(answered.map(\.conversation) == [withBob])

    try await bed.box.show(withAlice)
    try await bed.receive("on screen", at: start + 30)
    try await bed.openAll()
    #expect(await unread(bed.box).isEmpty)
    try await bed.box.show(nil)
    try await bed.receive("after it closed", at: start + 40)
    try await bed.openAll()
    #expect(await unread(try await bed.relaunched().box) == [withAlice], "the next launch still knows it")
  }

  /// The first message of all comes while the app is closed: the next launch says it is new.
  @Test func theFirstMessageThatComesWhileTheAppIsClosedIsNew() async throws {
    let bed = try await Bed()
    try await bed.receive("while it was closed", at: start + 3_600)
    bed.clock.set(start + 7_200)
    let next = try await bed.relaunched()
    try await next.openAll()
    #expect(await next.box.summaries(without: []).map(\.isUnread) == [true])
  }

  /// Its date is its writer's word: it must not stay on top of everything for good.
  @Test func aMessageFromTheFutureShowsAsItCame() async throws {
    let bed = try await Bed()
    let early = try Bed.message("next year", from: Bed.bob, at: start + 30_000_000)
    try bed.insert([try await Bed.wrap(early, at: start)])
    bed.clock.set(start + 10)
    try await bed.openAll()
    try await bed.receive("now", at: start + 20)
    bed.clock.set(start + 30)
    try await bed.openAll()
    #expect(await bed.box.summaries(without: []).map(\.last.text) == ["now", "next year"])
  }

  @Test func whatMutedPeopleWroteIsLeftOut() async throws {
    let bed = try await Bed()
    try await bed.receive("alone", at: start + 10)
    try await bed.receive("in the group", from: Bed.bob, to: [Bed.me, Bed.alice], at: start + 20)
    try await bed.receive("over it", to: [Bed.me, Bed.bob], at: start + 30)
    try await bed.openAll()
    let muted: Set = [Bed.alice.publicKey]
    let summaries = await bed.box.summaries(without: muted)
    #expect(summaries.map(\.last.text) == ["in the group"])
    let group = Bed.conversation(Bed.alice, Bed.bob)
    #expect(try await bed.box.messages(of: group, newest: 10, without: muted).messages.map(\.text) == ["in the group"])
  }

  /// Anybody in a group names it, and the newest name counts, on one line; an empty one takes it away.
  @Test func aGroupHasTheNameItWasGivenLast() async throws {
    let bed = try await Bed()
    bed.clock.set(start + 100)
    let group = Bed.conversation(Bed.alice, Bed.bob)
    func name(
      _ subject: String?, from writer: TestSigner = Bed.alice, in people: [TestSigner] = [Bed.alice, Bed.bob],
      at time: Int64
    ) async throws {
      let plain = try Bed.message("words", from: writer, to: [Bed.me] + people, at: time).event
      let named = UnsignedEvent(
        pubkey: plain.pubkey, createdAt: time, kind: plain.kind,
        tags: plain.tags + (subject.map { [["subject", $0]] } ?? []), content: plain.content)
      try bed.insert([try await Bed.wrap(DirectMessage(named, for: Bed.me.publicKey), at: time)])
      try await bed.openAll()
    }
    func shown(without muted: Set<PublicKey> = []) async -> [String?] {
      #expect(
        await bed.box.subject(of: group, without: muted)
          == bed.box.summaries(without: muted).first { $0.conversation == group }?.subject)
      return await bed.box.summaries(without: muted).map(\.subject)
    }
    try await name("Lunch", at: start + 10)
    try await name(nil, from: Bed.bob, at: start + 20)
    #expect(await shown() == ["Lunch"])
    try await name("Dinner\n at \(String(repeating: "e", count: 200))", from: Bed.bob, at: start + 30)
    #expect(await shown().first??.hasPrefix("Dinner at eee") == true)
    #expect(await shown().first??.count ?? 0 <= 100)
    #expect(await shown(without: [Bed.bob.publicKey]) == ["Lunch"])
    try await name("", at: start + 40)
    #expect(await shown() == [nil])
    // One person is called what they call themselves.
    try await name("Somebody else", in: [], at: start + 50)
    #expect(await shown() == [nil, nil])
  }

  /// A muted person writes in a group: nothing says so, until somebody else does.
  @Test func whatAMutedPersonWritesIsNotNew() async throws {
    let bed = try await Bed()
    let muted: Set = [Bed.alice.publicKey]
    bed.clock.set(start + 100)
    try await bed.receive("muted", to: [Bed.me, Bed.bob], at: start + 10)
    try await bed.openAll()
    #expect(await bed.box.summaries(without: []).map(\.isUnread) == [true])
    #expect(await bed.box.summaries(without: muted).isEmpty)
    try await bed.receive("read", from: Bed.bob, to: [Bed.me, Bed.alice], at: start + 20)
    try await bed.openAll()
    #expect(await bed.box.summaries(without: muted).map(\.isUnread) == [true])
    try await bed.box.show(Bed.conversation(Bed.alice, Bed.bob))
    try await bed.box.show(nil)
    try await bed.receive("muted again", to: [Bed.me, Bed.bob], at: start + 30)
    try await bed.openAll()
    #expect(await bed.box.summaries(without: muted).map(\.isUnread) == [false])
    #expect(await bed.box.summaries(without: []).map(\.isUnread) == [true])
  }

  /// A draft is not sent and not lost, and a key typed by mistake goes nowhere.
  @Test func aDraftStaysWithItsConversationWithoutPrivateKeys() async throws {
    let bed = try await Bed()
    let key = "nsec1" + String(repeating: "q", count: 58)
    try await bed.box.saveDraft("half a sentence \(key)", of: Bed.conversation(Bed.alice))
    let next = try await bed.relaunched().box
    #expect(await next.draft(of: Bed.conversation(Bed.alice)) == "half a sentence ")
    #expect(await next.draft(of: Bed.conversation(Bed.bob)).isEmpty)
    try await next.saveDraft("", of: Bed.conversation(Bed.alice))
    #expect(await next.draft(of: Bed.conversation(Bed.alice)).isEmpty)
  }
  /// "Show event": the event is as the relays have it, without a word of the text, which takes a second question.
  @Test func theEventOfAMessageGivesNothingAway() async throws {
    let bed = try await Bed()
    let conversation = Bed.conversation(Bed.alice)
    let wrap = try await bed.receive("a secret word", at: start + 10)
    try await bed.openAll()
    let message = try #require(try await bed.box.messages(of: conversation, newest: 1, without: []).messages.first)
    let found = try #require(try await bed.box.event(of: message.id, in: conversation))
    #expect(found.event.id == wrap.id && found.event.rawJSON == wrap.rawJSON && found.relays.isEmpty)
    #expect(!found.event.rawJSONString.contains("secret"))
    let decrypted = try #require(try await bed.box.decryptedEvent(of: message.id, in: conversation))
    #expect(decrypted.contains("a secret word") && !decrypted.contains("\"sig\""))
    // Nothing came back yet of what was written here.
    let own = try await bed.box.write("answer", to: conversation)
    #expect(try await bed.box.event(of: own, in: conversation) == nil)
    #expect(try await bed.box.decryptedEvent(of: own, in: conversation)?.contains("answer") == true)
  }
}
