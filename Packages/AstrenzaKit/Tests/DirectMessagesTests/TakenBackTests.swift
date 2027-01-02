import Compose
import DirectMessages
import NostrKit
import NostrTestSupport
import RelayCore
import Store
import Testing

private typealias Bed = BoxBed

/// A message its writer took back (docs/spec.md, "Direct messages").
struct TakenBackTests {
  private let start = BoxBed.start
  private let withAlice = BoxBed.conversation(BoxBed.alice)

  private func bed() async throws -> BoxBed {
    let bed = try await Bed()
    bed.clock.set(start + 100)
    return bed
  }

  /// It leaves the conversation, in whichever order the two come, and is not there at the next launch either, nor when it
  /// comes again in another wrap.
  @Test(arguments: [false, true]) func aMessageTakenBackLeaves(deletionFirst: Bool) async throws {
    let bed = try await bed()
    let message = try Bed.message("a mistake", at: start + 20)
    let events = [
      try await Bed.wrap(message, at: start + 20), try await Bed.takingBack([message.id], at: start + 30),
    ]
    try await bed.receive("kept", at: start + 10)
    for event in deletionFirst ? events.reversed() : events {
      try bed.insert([event])
      try await bed.openAll()
    }
    #expect(try await bed.texts(withAlice) == ["kept"])
    let next = try await bed.relaunched()
    try bed.insert([try await Bed.wrap(message, at: start + 20)])
    try await next.openAll()
    #expect(try await next.texts(withAlice) == ["kept"])
    #expect(try await bed.relaunched().texts(withAlice) == ["kept"])
    #expect(try bed.box.problems().isEmpty)
  }

  /// Nobody takes back what somebody else wrote, in a group neither, nor by signing with their own key in another's name.
  @Test func onlyItsWriterTakesAMessageBack() async throws {
    let bed = try await bed()
    let group = Bed.conversation(Bed.alice, Bed.bob)
    let message = try Bed.message("stays", to: [Bed.me, Bed.bob], at: start + 20)
    let forged = UnsignedEvent(
      pubkey: Bed.alice.publicKey, createdAt: start + 30, kind: 5, tags: [["e", message.id.hex]], content: "")
    let seal = Bed.bob.sign(
      createdAt: start + 30, kind: GiftWrap.sealKind,
      content: try await Bed.bob.encrypt(forged.json(id: message.id), to: Bed.me.publicKey))
    try bed.insert([
      try await Bed.wrap(message, at: start + 20),
      try await Bed.takingBack([message.id], by: Bed.bob, at: start + 30),
      try GiftWrap.wrap(seal, for: Bed.me.publicKey, now: start + 30),
    ])
    try await bed.openAll()
    #expect(try await bed.texts(group) == ["stays"])
    #expect(try bed.box.problems() == [.wrongSender: 1])
  }

  /// What is new is what is left: with the only new message the mark goes, and with the newest of two it stays.
  @Test func whatWasTakenBackIsNotNew() async throws {
    let bed = try await bed()
    let (first, second) = (try Bed.message("first", at: start + 10), try Bed.message("second", at: start + 20))
    let wraps = [try await Bed.wrap(first, at: start + 10), try await Bed.wrap(second, at: start + 20)]
    try bed.insert(wraps)
    try await bed.openAll()
    try bed.insert([try await Bed.takingBack([second.id], at: start + 30)])
    try await bed.openAll()
    #expect(await bed.box.summaries(without: []).flatMap(\.new).map(\.event) == [wraps[0].id])
    try await bed.box.show(withAlice)
    try await bed.box.show(nil)
    try await bed.receive("third", at: start + 40)
    try await bed.openAll()
    let third = try #require(try await bed.box.messages(of: withAlice, newest: 1, without: []).messages.first)
    try bed.insert([try await Bed.takingBack([third.id], at: start + 50)])
    try await bed.openAll()
    #expect(await bed.box.summaries(without: []).map(\.isUnread) == [false], "the first one was read")
    #expect(try await bed.texts(withAlice) == ["first"])
  }

  /// The last message of a conversation takes it along.
  @Test func aConversationGoesWithItsLastMessage() async throws {
    let bed = try await bed()
    let message = try Bed.message("the only one", at: start + 20)
    try bed.insert([
      try await Bed.wrap(message, at: start + 20), try await Bed.takingBack([message.id], at: start + 30),
    ])
    try await bed.openAll()
    #expect(await bed.box.summaries(without: []).isEmpty)
  }

  /// The account takes back with another app what this device is still sending: who has none yet gets none.
  @Test func whatTheAccountTookBackIsNotSentOn() async throws {
    let bed = try await bed()
    let carrier = Carrier(bed.store)
    let id = try await bed.box.write("not meant for you", to: withAlice)
    await bed.box.deliver(by: Bed.me, through: carrier)
    #expect(try await carrier.waiting(for: Bed.alice).count == 1)
    try bed.insert([try await Bed.takingBack([id], by: Bed.me, at: start + 110)])
    try await bed.openAll()
    #expect(await bed.box.summaries(without: []).isEmpty)
    // The app ended before it went on.
    let next = try await bed.relaunched()
    #expect(await next.box.summaries(without: []).isEmpty)
    await next.box.deliver(by: Bed.me, through: carrier)
    #expect(try await carrier.waiting(for: Bed.alice).isEmpty)
    #expect(try bed.store.outgoingMessages().isEmpty)
  }

  /// The word that it is taken back comes while it is being sent: nobody gets it from then on.
  @Test(arguments: Carrier.Step.allCases) func whatIsTakenBackWhileItIsSentGoesToNobody(step: Carrier.Step) async throws
  {
    let bed = try await bed()
    let carrier = Carrier(bed.store)
    await carrier.set(Bed.bob, [RelayURL("wss://bob.example.com")])
    let id = try await bed.box.write("not meant for you", to: Bed.conversation(Bed.alice, Bed.bob))
    await carrier.during(step) {
      try bed.insert([try await Bed.takingBack([id], by: Bed.me, at: start + 110)])
      try await bed.openAll()
    }
    await bed.box.deliver(by: Bed.me, through: carrier)
    #expect(try bed.store.outbox(account: Bed.me.publicKey).isEmpty)
    #expect(try bed.store.outgoingMessages().isEmpty)
  }

  /// A message may come in several wraps, and each keeps the text: none is left on the device.
  @Test func noCopyOfItsTextIsKept() async throws {
    let bed = try await bed()
    let message = try Bed.message("a mistake", at: start + 20)
    for time in 20...22 { try bed.insert([try await Bed.wrap(message, at: start + Int64(time))]) }
    try await bed.openAll()
    let next = try await bed.relaunched()
    try bed.insert([try await Bed.takingBack([message.id], at: start + 30)])
    try await next.openAll()
    #expect(try bed.store.sealedMessages(after: nil, limit: 10).count == 1, "the word that it was taken back")
  }
}
