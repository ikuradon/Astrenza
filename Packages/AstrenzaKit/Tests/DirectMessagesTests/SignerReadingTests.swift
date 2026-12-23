import Compose
import NostrCrypto
import NostrKit
import NostrTestSupport
import RelayCore
import SignerCore
import Store
import Testing

@testable import DirectMessages

/// The account's key as a remote signer has it: every question takes its user's time, and may be answered with no.
actor AskedSigner: AccountSigner {
  nonisolated let publicKey = BoxBed.me.publicKey
  nonisolated var mayTakeLong: Bool { true }
  /// What it says instead, by the wrap it is asked about; `always` to whatever is not in there.
  private var failures: [String: SignerFailure] = [:]
  private var always: SignerFailure?
  /// The wraps it was asked about, in order, and how often it encrypted.
  private(set) var asked: [EventID] = []
  private(set) var encrypted = 0
  /// Encrypts so often before it says no.
  private var encryptsAtMost = Int.max
  private var wraps: [String: EventID] = [:]

  func knows(_ events: [Event]) { for event in events { wraps[event.content] = event.id } }
  func says(_ failure: SignerFailure?, to event: Event? = nil) {
    if let event { failures[event.content] = failure } else { always = failure }
  }
  func set(encryptsAtMost new: Int) { encryptsAtMost = new }
  func forgetAsked() { asked = [] }

  func sign(_ draft: EventDraft) async throws -> Event { try await BoxBed.me.sign(draft) }
  func decryptOwn(_ payload: String) async throws -> String { try await BoxBed.me.decryptOwn(payload) }

  func encrypt(_ text: String, to person: PublicKey) async throws -> String {
    guard encrypted < encryptsAtMost else { throw always ?? .refused(nil) }
    encrypted += 1
    return try await BoxBed.me.encrypt(text, to: person)
  }

  func decrypt(_ payload: String, from person: PublicKey) async throws -> String {
    // The seal inside is a second question about the same message.
    if let wrap = wraps[payload] {
      asked.append(wrap)
      if let failure = failures[payload] ?? always { throw failure }
    }
    return try await BoxBed.me.decrypt(payload, from: person)
  }
}

/// Reading with a remote signer (docs/spec.md, "Direct messages"): its user may have to confirm every question, so few
/// are asked in vain, and none twice.
struct SignerReadingTests {
  typealias Bed = BoxBed
  private static let alice = Bed.conversation(Bed.alice)

  /// Messages "1" (the oldest) to `count`, and the signer that is asked about them.
  private func received(_ count: Int, in bed: Bed) async throws -> ([Event], AskedSigner) {
    var wraps: [Event] = []
    for number in 1...count {
      // A wrap's own date is random; these come in order.
      let time = Bed.start - 200_000 + Int64(number)
      let message = try Bed.message("\(number)", at: time)
      let seal = try await Bed.alice.sign(GiftWrap.seal(message, for: Bed.me.publicKey, by: Bed.alice, now: time))
      let content = try Bed.bob.accountKey.encryptNIP44(seal.rawJSONString, to: Bed.me.publicKey)
      wraps.append(
        Bed.bob.sign(createdAt: time, kind: GiftWrap.kind, tags: [["p", Bed.me.publicKey.hex]], content: content))
    }
    try bed.insert(wraps)
    let signer = AskedSigner()
    await signer.knows(wraps)
    return (wraps, signer)
  }

  private func openAll(_ bed: Bed, by signer: AskedSigner) async throws {
    while try await bed.box.openNext(by: signer) > 0 {}
  }

  @Test func theNewestIsAskedAboutFirstAndEachOnce() async throws {
    let bed = try await Bed()
    let (wraps, signer) = try await received(3, in: bed)
    #expect(try await bed.box.openNext(by: signer) == 1)
    #expect(try await bed.texts(Self.alice) == ["3"])
    try await openAll(bed, by: signer)
    let next = try await bed.relaunched()
    try await openAll(next, by: signer)
    #expect(try await next.texts(Self.alice) == ["1", "2", "3"])
    #expect(await signer.asked == wraps.map(\.id).reversed())
  }

  /// After three in a row it is left alone, at the next launch too, until its user wants to read. Then what it said no
  /// to comes first, and does not keep the older ones closed when it still says no.
  @Test func threeRefusalsStopTheQuestionsUntilTheUserWantsThem() async throws {
    let bed = try await Bed()
    let (wraps, signer) = try await received(8, in: bed)
    await signer.says(.refused("not allowed"))
    try await openAll(bed, by: signer)
    #expect(await signer.asked == wraps.suffix(3).map(\.id).reversed())
    #expect(await bed.box.reading == SignerReading(stopped: .refused, failure: .refused("not allowed"), left: 3))

    let next = try await bed.relaunched()
    try await openAll(next, by: signer)
    #expect(await signer.asked.count == 3)
    #expect(await next.box.reading == SignerReading(stopped: .refused, failure: nil, left: 3))

    await signer.says(nil)
    for wrap in wraps.suffix(3) { await signer.says(.refused(nil), to: wrap) }
    try await next.box.askSignerAgain()
    try await openAll(next, by: signer)
    #expect(try await next.texts(Self.alice) == ["1", "2", "3", "4", "5"])
    let reading = await next.box.reading
    #expect(reading.stopped == nil && reading.left == 3)

    for wrap in wraps { await signer.says(nil, to: wrap) }
    await signer.forgetAsked()
    try await openAll(next, by: signer)
    #expect(await signer.asked.isEmpty, "asked again without being wanted")
    try await next.box.askSignerAgain()
    try await openAll(next, by: signer)
    #expect(try await next.texts(Self.alice).count == 8)
    #expect(await next.box.reading == SignerReading(stopped: nil, failure: nil, left: 0))
    #expect(try bed.store.messageProblems().isEmpty)
  }

  /// One it said nothing about is asked about again at the next launch, and one nobody could ask about at once. Neither
  /// is given up.
  @Test func silenceIsNoVerdict() async throws {
    let bed = try await Bed()
    let (wraps, signer) = try await received(2, in: bed)
    await signer.says(.unreachable)
    await #expect(throws: SignerFailure.unreachable) { try await bed.box.openNext(by: signer) }
    #expect(await bed.box.reading.left == 0)
    await signer.says(nil)
    await signer.says(.silent, to: wraps[1])
    try await openAll(bed, by: signer)
    #expect(try await bed.texts(Self.alice) == ["1"])
    #expect(await bed.box.reading.left == 1)
    await signer.says(nil, to: wraps[1])
    let next = try await bed.relaunched()
    try await openAll(next, by: signer)
    #expect(try await next.texts(Self.alice) == ["1", "2"])
  }

  /// The answer comes when the account was left, or its connection removed: nothing is written any more.
  @Test func aLateAnswerGoesNowhere() async throws {
    let bed = try await Bed()
    let (_, signer) = try await received(1, in: bed)
    await bed.box.close()
    await #expect(throws: CancellationError.self) { try await bed.box.openNext(by: signer) }
    #expect(try bed.store.sealedMessages(after: nil, limit: 1).isEmpty)
    #expect(try bed.store.unopenedMessages(account: Bed.me.publicKey, limit: 9).count == 1)
  }

  /// The signer signs for one of two people and is gone, then says no to the second: the first still gets the message,
  /// in the wrap made for them, and its user is not asked about them again.
  @Test func whatTheSignerDidIsKeptWhenItStops() async throws {
    let bed = try await Bed()
    let carrier = Carrier(bed.store)
    await carrier.set(Bed.bob, [RelayURL("wss://bob.example.com")])
    let group = Bed.conversation(Bed.alice, Bed.bob)
    try await bed.box.write("hi all", to: group)
    let signer = AskedSigner()
    await signer.set(encryptsAtMost: 1)
    await signer.says(.unreachable)
    await bed.box.deliver(by: signer, through: carrier)
    let first = try await carrier.waiting(for: Bed.alice) + carrier.waiting(for: Bed.bob)
    #expect(first.count == 1)
    #expect(try await bed.box.messages(of: group, newest: 1, without: []).messages.last?.delivery == .waiting)

    try await carrier.took(first[0])
    bed.clock.set(Bed.start + 60)
    await signer.says(.refused(nil))
    await bed.box.deliver(by: signer, through: carrier)
    #expect(await signer.encrypted == 1)
    let delivery = try await bed.box.messages(of: group, newest: 1, without: []).messages.last?.delivery
    guard case .failed(let missed, .notSigned, nobodyGotIt: false) = delivery else {
      Issue.record("\(String(describing: delivery))")
      return
    }
    #expect(missed.count == 1 && missed.first?.hex != first[0].tags(named: "p").first?.value)
  }

  /// The copy for the account's other devices is read from what this one wrote.
  @Test func theOwnCopyIsNotAskedAbout() async throws {
    let bed = try await Bed()
    let carrier = Carrier(bed.store)
    let signer = AskedSigner()
    try await bed.box.write("hello", to: Self.alice)
    await bed.box.deliver(by: signer, through: carrier)
    try await carrier.took(try #require(try await carrier.waiting(for: Bed.alice).first))
    await bed.box.deliver(by: signer, through: carrier)
    let copy = try #require(try await carrier.waiting(for: Bed.me).first)
    await signer.knows([copy])
    await signer.says(.refused(nil))
    try await openAll(bed, by: signer)
    #expect(await signer.asked.isEmpty)
    #expect(await bed.box.reading.left == 0)
    await bed.box.deliver(by: signer, through: carrier)
    #expect(try bed.store.outgoingMessages().isEmpty)
    #expect(try await bed.texts(Self.alice) == ["hello"])
  }
}
