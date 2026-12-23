import AccountKeys
import Compose
import Foundation
import NostrCrypto
import NostrKit
import NostrTestSupport
import RelayCore
import Store
import StoreCore
import SyncCore
import Testing

@testable import DirectMessages

/// The sync's outbox without relays: what a relay does with a wrap, the test says.
private actor Carrier: MessageCarrier {
  private let store: GRDBStore
  /// Where people take messages, as the relays say; who is missing here, nobody answers about.
  var relays: [PublicKey: [RelayURL]] = [BoxBed.alice.publicKey: [RelayURL("wss://alice.example.com")]]
  var isStopped = false
  /// Lookups wait until they are cancelled.
  var isSilent = false
  private(set) var lookUps = 0

  struct Stopped: Error {}

  init(_ store: GRDBStore) { self.store = store }

  func set(_ person: TestSigner, _ relays: [RelayURL]?) { self.relays[person.publicKey] = relays }
  func set(isStopped new: Bool) { isStopped = new }
  func set(isSilent new: Bool) { isSilent = new }

  func lookUpMessageRelays(of people: [PublicKey]) async -> [PublicKey: [RelayURL]] {
    lookUps += 1
    if isSilent {
      try? await Task.sleep(for: .seconds(3_600))
      return [:]
    }
    return relays.filter { people.contains($0.key) }
  }

  /// The account's own copy goes out without a list of the account's.
  func publish(wrap: Event) throws {
    if isStopped { throw Stopped() }
    let receiver = wrap.tags(named: "p").first?.value.flatMap(PublicKey.init(hex:))
    guard receiver == BoxBed.me.publicKey || receiver.flatMap({ relays[$0] })?.isEmpty == false else {
      throw NoMessageRelays()
    }
    let entry = OutboxEntry(
      event: wrap, createdAt: BoxBed.start, relays: [OutboxRelay(relay: RelayURL("wss://relay.example.com"))],
      isPlanned: true, account: BoxBed.me.publicKey)
    _ = try store.insert(try #require(VerifiedEvent(verifying: wrap)), outbox: entry, dropping: [])
  }

  func discard(_ id: EventID) { try? store.discardOutbox([id]) }

  /// The wraps that wait for a relay, by who they are for.
  func waiting(for person: TestSigner) throws -> [Event] {
    try store.outbox(account: BoxBed.me.publicKey).filter { $0.status == .waiting }.map(\.event)
      .filter { $0.tags(named: "p").first?.value == person.publicKey.hex }
  }

  func took(_ wrap: Event) throws { try store.removeOutbox(wrap.id) }

  func refused(_ wrap: Event) throws {
    var entry = try #require(try store.outbox(account: BoxBed.me.publicKey).first { $0.id == wrap.id })
    entry.relays[0].progress = .refused
    entry.relays[0].reason = "blocked: no"
    try store.saveOutbox(entry)
  }
}

/// What the account writes shows at once, reaches everybody it is for once, and is never lost without a word
/// (docs/spec.md, "Direct messages").
struct MessageSendingTests {
  typealias Bed = BoxBed
  private static let toAlice = Bed.conversation(Bed.alice)

  private func delivery(_ bed: Bed, _ conversation: Conversation = toAlice) async throws -> MessageDelivery? {
    try await bed.box.messages(of: conversation, newest: 1, without: []).messages.last?.delivery
  }

  /// The person gets a wrap only they can open; the account's own copy follows once they have it, and takes the place
  /// of what this device kept.
  @Test func aMessageReachesThePersonAndThenTheAccountsOtherDevices() async throws {
    let bed = try await Bed()
    let carrier = Carrier(bed.store)
    try await bed.receive("question", at: Bed.start - 10)
    try await bed.openAll()
    try await bed.box.saveDraft("answ", of: Self.toAlice)
    try await bed.box.write("answer", to: Self.toAlice)
    #expect(try await bed.texts(Self.toAlice) == ["question", "answer"])
    #expect(try await delivery(bed) == .waiting)
    #expect(await bed.box.draft(of: Self.toAlice).isEmpty)

    await bed.box.deliver(by: Bed.me, through: carrier)
    let wrap = try #require(try await carrier.waiting(for: Bed.alice).first)
    #expect(try await GiftWrap.open(wrap, by: Bed.alice).text == "answer")
    #expect(try await carrier.waiting(for: Bed.me).isEmpty, "a copy of what nobody got")
    #expect(try await delivery(bed) == .waiting)

    try await carrier.took(wrap)
    await bed.box.deliver(by: Bed.me, through: carrier)
    #expect(try await delivery(bed) == .sent)
    let copy = try #require(try await carrier.waiting(for: Bed.me).first)
    try await bed.openAll()
    await bed.box.deliver(by: Bed.me, through: carrier)
    #expect(try bed.store.outgoingMessages().isEmpty)
    #expect(try await GiftWrap.open(copy, by: Bed.me).text == "answer")

    let again = try await bed.relaunched()
    #expect(try await again.texts(Self.toAlice) == ["question", "answer"])
    #expect(try await delivery(again) == .sent)
  }

  /// The app ended at any step: the next launch goes on with the wrap it made, and makes no second one.
  @Test func aRelaunchGoesOnAndSendsNothingTwice() async throws {
    let bed = try await Bed()
    let carrier = Carrier(bed.store)
    try await bed.box.write("hello", to: Self.toAlice)
    let second = try await bed.relaunched()
    #expect(try await second.texts(Self.toAlice) == ["hello"])
    await carrier.set(isStopped: true)
    await second.box.deliver(by: Bed.me, through: carrier)

    let third = try await bed.relaunched()
    await carrier.set(isStopped: false)
    // Without the key: only the wrap made before can go out now.
    await third.box.deliver(by: nil, through: carrier)
    let wrap = try #require(try await carrier.waiting(for: Bed.alice).first)

    let fourth = try await bed.relaunched()
    await fourth.box.deliver(by: Bed.me, through: carrier)
    #expect(try await carrier.waiting(for: Bed.alice) == [wrap])
    try await carrier.took(wrap)
    await fourth.box.deliver(by: Bed.me, through: carrier)
    #expect(try await delivery(fourth) == .sent)
    #expect(try await carrier.waiting(for: Bed.alice).isEmpty)
  }

  /// Without a word from the person's relays a message waits; that they name no relay for messages is a reason not to
  /// send it, until they name one.
  @Test func aPersonWhoTakesNoMessagesIsSaid() async throws {
    let bed = try await Bed()
    let carrier = Carrier(bed.store)
    await carrier.set(Bed.alice, nil)
    let id = try await bed.box.write("hello", to: Self.toAlice)
    await bed.box.deliver(by: Bed.me, through: carrier)
    #expect(try await delivery(bed) == .waiting)
    await carrier.set(Bed.alice, [])
    bed.clock.set(Bed.start + 60)
    await bed.box.deliver(by: Bed.me, through: carrier)
    #expect(try await delivery(bed) == .failed([Bed.alice.publicKey], .takesNone, nobodyGotIt: true))
    #expect(await bed.box.summaries(without: []).first?.hasFailed == true)

    await carrier.set(Bed.alice, [RelayURL("wss://alice.example.com")])
    try await bed.box.retry(id, through: carrier)
    await bed.box.deliver(by: Bed.me, through: carrier)
    #expect(try await delivery(bed) == .waiting)
    #expect(try await carrier.waiting(for: Bed.alice).count == 1)
  }

  /// What no relay took goes out again in a new wrap, since the date of the first one may be older by then than what the
  /// person still asks for. The message in it is the same one.
  @Test func whatNoRelayTookIsTriedAgainOrDropped() async throws {
    let bed = try await Bed()
    let carrier = Carrier(bed.store)
    let id = try await bed.box.write("hello", to: Self.toAlice)
    await bed.box.deliver(by: Bed.me, through: carrier)
    let wrap = try #require(try await carrier.waiting(for: Bed.alice).first)
    try await carrier.refused(wrap)
    await bed.box.deliver(by: Bed.me, through: carrier)
    let refused = MessageFailure.refused(RelayURL("wss://relay.example.com"), "blocked: no")
    #expect(try await delivery(bed) == .failed([Bed.alice.publicKey], refused, nobodyGotIt: true))
    try await bed.box.retry(id, through: carrier)
    await bed.box.deliver(by: Bed.me, through: carrier)
    let again = try #require(try await carrier.waiting(for: Bed.alice).first)
    #expect(again.id != wrap.id)
    #expect(try await GiftWrap.open(again, by: Bed.alice).id == id)
    #expect(try bed.store.outbox(account: Bed.me.publicKey).map(\.id) == [again.id])

    try await carrier.refused(again)
    await bed.box.deliver(by: Bed.me, through: carrier)
    try await bed.box.discard(id, through: carrier)
    #expect(await bed.box.summaries(without: []).isEmpty)
    #expect(try bed.store.outbox(account: Bed.me.publicKey).isEmpty)
    #expect(try await bed.relaunched().box.summaries(without: []).isEmpty)
  }

  /// The person's list became empty after the message was wrapped for them: it does not say "Sending…" for ever.
  @Test func aWrapWithNowhereToGoIsSaid() async throws {
    let bed = try await Bed()
    let carrier = Carrier(bed.store)
    try await bed.box.write("hello", to: Self.toAlice)
    await carrier.set(isStopped: true)
    await bed.box.deliver(by: Bed.me, through: carrier)
    await carrier.set(isStopped: false)
    await carrier.set(Bed.alice, [])
    await bed.box.deliver(by: Bed.me, through: carrier)
    #expect(try await delivery(bed) == .failed([Bed.alice.publicKey], .takesNone, nobodyGotIt: true))
  }

  /// The question where people take messages was cut off, by a screen that closed or by a switch: nobody counts as not
  /// reached, and the next call asks again at once.
  @Test func aLookUpCutOffSaysNothingAboutAnybody() async throws {
    let bed = try await Bed()
    let carrier = Carrier(bed.store)
    await carrier.set(isSilent: true)
    try await bed.box.write("hello", to: Self.toAlice)
    bed.clock.set(Bed.start + 100_000)
    let cut = Task { await bed.box.deliver(by: Bed.me, through: carrier) }
    while await carrier.lookUps == 0 { await Task.yield() }
    cut.cancel()
    await cut.value
    #expect(try await delivery(bed) == .waiting)
    await carrier.set(isSilent: false)
    await bed.box.deliver(by: Bed.me, through: carrier)
    #expect(try await carrier.waiting(for: Bed.alice).count == 1)
  }

  /// The account is left, or its key taken away: whoever still holds the box writes nothing any more.
  @Test func aClosedBoxWritesNothing() async throws {
    let bed = try await Bed()
    try await bed.receive("came", at: Bed.start - 10)
    await bed.box.close()
    await #expect(throws: (any Error).self) { try await bed.box.saveDraft("late", of: Self.toAlice) }
    await #expect(throws: (any Error).self) { try await bed.box.write("late", to: Self.toAlice) }
    await #expect(throws: (any Error).self) { try await bed.box.openNext(by: Bed.me) }
    let next = try await bed.relaunched()
    #expect(await next.box.draft(of: Self.toAlice).isEmpty)
    #expect(try bed.store.outgoingMessages().isEmpty)
    #expect(try bed.store.unopenedMessages(account: Bed.me.publicKey, limit: 10).count == 1)
  }

  /// Everybody in a group gets a wrap of their own, and who could not get one is named.
  @Test func aGroupNamesWhoWasNotReached() async throws {
    let bed = try await Bed()
    let carrier = Carrier(bed.store)
    await carrier.set(Bed.bob, [])
    let group = Bed.conversation(Bed.alice, Bed.bob)
    try await bed.receive("hi both", to: [Bed.me, Bed.bob], at: Bed.start - 10)
    try await bed.openAll()
    try await bed.box.write("hi all", to: group)
    await bed.box.deliver(by: Bed.me, through: carrier)
    let wrap = try #require(try await carrier.waiting(for: Bed.alice).first)
    #expect(
      try await GiftWrap.open(wrap, by: Bed.alice).conversation.people == [Bed.bob, Bed.me].map(\.publicKey).sorted())
    try await carrier.took(wrap)
    await bed.box.deliver(by: Bed.me, through: carrier)
    #expect(try await delivery(bed, group) == .failed([Bed.bob.publicKey], .takesNone, nobodyGotIt: false))
  }

  private struct Refusing: AccountSigner {
    let error: any Error
    var publicKey: PublicKey { BoxBed.me.publicKey }
    func sign(_ draft: EventDraft) async throws -> Event { throw error }
    func decryptOwn(_ payload: String) async throws -> String { throw error }
    func encrypt(_ text: String, to person: PublicKey) async throws -> String { throw error }
    func decrypt(_ payload: String, from person: PublicKey) async throws -> String { throw error }
  }

  /// A key that cannot be asked now is asked again; a signer that says no is the user's to ask again.
  @Test func aLockedKeyWaitsAndARefusalIsSaid() async throws {
    let bed = try await Bed()
    let carrier = Carrier(bed.store)
    try await bed.box.write("hello", to: Self.toAlice)
    await bed.box.deliver(by: Refusing(error: AccountKeyError.keychain(-25308)), through: carrier)
    #expect(try await delivery(bed) == .waiting)
    bed.clock.set(Bed.start + 60)
    await bed.box.deliver(by: Refusing(error: CancellationError()), through: carrier)
    #expect(try await delivery(bed) == .failed([Bed.alice.publicKey], .notSigned, nobodyGotIt: true))
    #expect(try await carrier.waiting(for: Bed.alice).isEmpty)
  }

  @Test func aPrivateKeyIsRefusedAndNothingIsKept() async throws {
    let bed = try await Bed()
    let key = "nsec1" + String(repeating: "q", count: 58)
    await #expect(throws: ComposeRefusal.containsPrivateKey) { try await bed.box.write("my \(key)", to: Self.toAlice) }
    #expect(await bed.box.summaries(without: []).isEmpty)
    #expect(try bed.store.outgoingMessages().isEmpty)
  }

  /// The same text twice within a second is two messages.
  @Test func twoEqualMessagesAreTwo() async throws {
    let bed = try await Bed()
    for _ in 0..<2 { try await bed.box.write("ok", to: Self.toAlice) }
    #expect(try await bed.texts(Self.toAlice) == ["ok", "ok"])
  }
}
