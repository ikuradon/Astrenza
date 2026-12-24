import AstrenzaCore
import Foundation
import NostrCrypto
import NostrKit
import NostrTestSupport
import RelayCore
import Testing

@testable import SignerCore

private let client = TestSigner(label: "signer-client")
private let signer = TestSigner(label: "signer-own")
private let stranger = TestSigner(label: "signer-stranger")
private let account = TestSigner(label: "signer-account")
private let one = RelayURL("wss://relay.example.com/one")
private let two = RelayURL("wss://relay.example.com/two")
private let draft = EventDraft(kind: 1, content: "hello", createdAt: 1_700_000_000)

/// The machine with what it did, so that a test reads as a conversation.
private struct Talk {
  var machine: SignerMachine
  var now = Instant.zero
  var sent: [(outgoing: SignerMachine.Outgoing, relays: [RelayURL])] = []
  var ended: [SignerRequestID: Result<SignerAnswer, SignerFailure>] = [:]
  var pages: [SignerPage?] = []
  var found: PublicKey?
  var wake: Instant?

  init(relays: [RelayURL] = [one]) {
    machine = SignerMachine(clientKey: client.accountKey, signer: signer.publicKey, relays: relays)
  }

  init(_ invitation: SignerInvitation) {
    machine = SignerMachine(clientKey: client.accountKey, invitation: invitation)
  }

  mutating func feed(_ input: SignerMachine.Input) {
    for command in machine.handle(input, now: now) {
      switch command {
      case .send(let outgoing, let relays): sent.append((outgoing, relays))
      case .ended(let id, let result): ended[id] = result
      case .found(let key): found = key
      case .page(let page): pages.append(page)
      case .schedule(let at): wake = at
      }
    }
  }

  @discardableResult
  mutating func ask(_ call: SignerCall, _ name: String = "a") -> SignerRequestID {
    let id = SignerRequestID(name)
    feed(.ask(id, call))
    return id
  }

  /// An answer as it comes from a relay.
  mutating func answer(
    _ id: String, _ result: String?, error: String? = nil, from author: TestSigner = signer
  ) throws {
    var reply: [String: String] = ["id": id]
    reply["result"] = result
    reply["error"] = error
    let text = try #require(String(bytes: try JSONEncoder().encode(reply), encoding: .utf8))
    let content = try author.accountKey.encryptNIP44(text, to: client.publicKey)
    feed(.received(author.sign(createdAt: 1, kind: 24_133, tags: [["p", client.publicKey.hex]], content: content)))
  }

  /// Moves on to the next time limit.
  mutating func expire() throws {
    now = try #require(wake)
    feed(.timer)
  }

  func failure(_ id: SignerRequestID) -> SignerFailure? {
    if case .failure(let failure) = ended[id] { failure } else { nil }
  }

  func message(_ index: Int) throws -> [String: Any] {
    try #require(try JSONSerialization.jsonObject(with: Data(sent[index].outgoing.text.utf8)) as? [String: Any])
  }
}

struct SignerMachineTests {
  @Test func asksOnceItIsListenedAndTakesTheAnswer() throws {
    var talk = Talk()
    let id = talk.ask(.sign(draft))
    #expect(talk.sent.isEmpty)
    talk.feed(.served(one))
    let message = try talk.message(0)
    #expect(message["id"] as? String == "a" && message["method"] as? String == "sign_event")
    let unsigned = try #require((message["params"] as? [String])?.first)
    let fields = try #require(try JSONSerialization.jsonObject(with: Data(unsigned.utf8)) as? [String: Any])
    #expect(Set(fields.keys) == ["kind", "content", "tags", "created_at"] && fields["content"] as? String == "hello")
    let event = try account.accountKey.sign(draft)
    try talk.answer("a", event.rawJSONString)
    #expect(talk.ended[id] == .success(.signed(event)))
  }

  /// Somebody else who knows the request, an answer to nothing, and noise.
  @Test func onlyTheSignersAnswerToAnOpenRequestCounts() throws {
    var talk = Talk()
    talk.feed(.served(one))
    let id = talk.ask(.account)
    try talk.answer("a", stranger.publicKey.hex, from: stranger)
    try talk.answer("b", stranger.publicKey.hex)
    talk.feed(
      .received(signer.sign(createdAt: 1, kind: 24_133, tags: [["p", client.publicKey.hex]], content: "not encrypted")))
    #expect(talk.ended.isEmpty)
    try talk.answer("a", account.publicKey.hex)
    #expect(talk.ended[id] == .success(.account(account.publicKey)))
  }

  @Test func anInvitationIsAnsweredOnlyByWhoReturnsTheSecret() throws {
    let invitation = SignerInvitation(client: client.publicKey, relays: [one])
    var talk = Talk(invitation)
    talk.feed(.served(one))
    try talk.answer("x", "ack", from: stranger)
    try talk.answer("x", "a guess", from: stranger)
    try talk.answer("x", invitation.secret.text, error: "no", from: stranger)
    #expect(talk.found == nil && talk.machine.isWaiting)
    try talk.answer("x", invitation.secret.text)
    #expect(talk.found == signer.publicKey && !talk.machine.isWaiting)
    // From here on it is that signer and nobody else, the secret or not.
    let id = talk.ask(.account)
    try talk.answer("a", stranger.publicKey.hex, from: stranger)
    try talk.answer("x", invitation.secret.text, from: stranger)
    #expect(talk.ended.isEmpty && talk.sent.first?.outgoing.signer == signer.publicKey)
    try talk.answer("a", account.publicKey.hex)
    #expect(talk.ended[id] == .success(.account(account.publicKey)))
  }

  /// The answer may have come while nobody listened.
  @Test func asksAgainOnARelayThatWasLostAndTakesEitherAnswer() throws {
    var talk = Talk(relays: [one, two])
    talk.feed(.served(one))
    let id = talk.ask(.sign(draft))
    // The second relay gets the same event: a signer on both is asked once.
    talk.feed(.served(two))
    #expect(talk.sent.map(\.outgoing.attempt) == [1, 1] && talk.sent.map(\.relays) == [[one], [two]])
    for _ in 0..<5 {
      talk.feed(.unserved(one))
      talk.feed(.served(one))
    }
    #expect(talk.sent.dropFirst(2).map(\.outgoing.attempt) == [2, 3], "not for ever")
    #expect(Set(talk.sent.map(\.outgoing.text)).count == 1)
    let event = try account.accountKey.sign(draft)
    try talk.answer("a", event.rawJSONString)
    #expect(talk.ended[id] == .success(.signed(event)))
  }

  /// The phone changes its network: both relays drop and come back, each time as one more attempt.
  @Test func relaysThatDropTogetherAreOneMoreAttempt() throws {
    var talk = Talk(relays: [one, two])
    for relay in [one, two] { talk.feed(.served(relay)) }
    talk.ask(.sign(draft))
    for _ in 0..<3 {
      for relay in [one, two] { talk.feed(.unserved(relay)) }
      for relay in [one, two] { talk.feed(.served(relay)) }
    }
    #expect(talk.sent.map(\.outgoing.attempt) == [1, 2, 2, 3, 3])
    #expect(talk.sent.map(\.relays) == [[one, two], [one], [two], [one], [two]])
  }

  /// The secret of an address counts once: a second `connect` would be refused by the signer that took the first.
  @Test func neverConnectsTwice() throws {
    var talk = Talk()
    talk.feed(.served(one))
    let id = talk.ask(.connect(ConnectionSecret("open-sesame")))
    let params = try #require(try talk.message(0)["params"] as? [String])
    #expect(params.prefix(3) == [signer.publicKey.hex, "open-sesame", SignerPermissions.text])
    talk.feed(.unserved(one))
    talk.feed(.served(one))
    #expect(try talk.message(1)["method"] as? String == "get_public_key")
    // Its user has not agreed yet.
    try talk.answer("a-check", nil, error: "unauthorized")
    #expect(talk.ended.isEmpty)
    talk.feed(.unserved(one))
    talk.feed(.served(one))
    try talk.answer("a-check", account.publicKey.hex)
    #expect(talk.ended[id] == .success(.connected))
  }

  @Test func saysWhyThereIsNoAnswer() throws {
    var talk = Talk()
    let unreached = talk.ask(.sign(draft), "unreached")
    try talk.expire()
    #expect(talk.failure(unreached) == .unreachable && talk.now == .seconds(25))
    talk.feed(.served(one))
    let silent = talk.ask(.sign(draft), "silent")
    try talk.expire()
    #expect(talk.failure(silent) == .silent && talk.now == .seconds(145))
    let follows = EventDraft(
      kind: 3, content: "", tags: Array(repeating: ["p", account.publicKey.hex], count: 1000), createdAt: 1)
    let long = talk.ask(.sign(follows), "long")
    try talk.expire()
    #expect(talk.failure(long) == .tooLong)
    let refused = talk.ask(.sign(draft), "refused")
    try talk.answer("refused", nil, error: "not\nallowed")
    #expect(talk.failure(refused) == .refused("not\u{FFFD}allowed"))
    let wrong = talk.ask(.account, "wrong")
    try talk.answer("wrong", "nobody")
    #expect(talk.failure(wrong) == .wrongAnswer)
    let blocked = talk.ask(.account, "blocked")
    talk.feed(.notTaken(blocked, by: one))
    #expect(talk.failure(blocked) == .notTaken)
    // The words of a signer that refuses to connect may repeat the secret.
    let connect = talk.ask(.connect(ConnectionSecret("open-sesame")), "connect")
    try talk.answer("connect", nil, error: "bad secret open-sesame")
    #expect(talk.failure(connect) == .refused(nil))
    let left = talk.ask(.account, "left")
    talk.feed(.close)
    let late = talk.ask(.account, "late")
    #expect(talk.failure(left) == .ended && talk.failure(late) == .ended)
  }

  @Test func asksAboutOnePageAtATimeAndGoesOnWaiting() throws {
    var talk = Talk()
    talk.feed(.served(one))
    let (first, second, third) = (talk.ask(.sign(draft), "1"), talk.ask(.sign(draft), "2"), talk.ask(.account, "3"))
    try talk.answer("1", "auth_url", error: "https://signer.example.com/allow?token=1")
    try talk.answer("2", "auth_url", error: "https://signer.example.com/allow?token=2")
    #expect(talk.pages.map { $0?.host } == ["signer.example.com"])
    let page = try #require(talk.pages.compactMap(\.self).first)
    // Asked about once, however often the signer says it.
    talk.feed(.answerPage(page, open: true))
    try talk.answer("1", "auth_url", error: "https://signer.example.com/allow?token=1")
    #expect(talk.pages.map { $0?.url.query() } == ["token=1", "token=2"])
    let other = try #require(talk.pages.compactMap(\.self).last)
    talk.feed(.answerPage(other, open: false))
    #expect(talk.failure(second) == .declined && talk.pages.last == .some(nil))
    talk.now = .seconds(200)
    talk.feed(.timer)
    #expect(talk.failure(third) == .silent && talk.ended[first] == nil)
    let event = try account.accountKey.sign(draft)
    try talk.answer("1", event.rawJSONString)
    #expect(talk.ended[first] == .success(.signed(event)))
  }

  @Test(arguments: [
    "http://signer.example.com/allow", "https://127.0.0.1/", "https://a@signer.example.com", "tel:1", "",
  ])
  func opensNoOtherPage(_ url: String) throws {
    var talk = Talk()
    talk.feed(.served(one))
    let id = talk.ask(.sign(draft))
    try talk.answer("a", "auth_url", error: url)
    #expect(talk.failure(id) == .unusablePage && talk.pages.isEmpty)
  }

  /// The user confirms in the signer's own app, with this one asleep behind it for longer than the limit.
  @Test func waitsOnAfterTheAppSlept() throws {
    var talk = Talk()
    talk.feed(.served(one))
    let id = talk.ask(.sign(draft))
    talk.feed(.paused)
    #expect(talk.wake == nil)
    talk.feed(.unserved(one))
    talk.now = .seconds(600)
    talk.feed(.timer)
    talk.feed(.resumed)
    #expect(talk.ended.isEmpty && talk.wake == .seconds(630))
    talk.feed(.served(one))
    #expect(talk.sent.count == 2)
    let event = try account.accountKey.sign(draft)
    try talk.answer("a", event.rawJSONString)
    #expect(talk.ended[id] == .success(.signed(event)))
  }

  @Test func followsTheSignerOnlyToPublicRelays() throws {
    var talk = Talk()
    talk.feed(.served(one))
    let id = talk.ask(.relays)
    let inside = "wss:" + "//10.0.0.1"
    try talk.answer("a", #"["ws://relay.example.com","\#(inside)","wss://relay.example.com/two"]"#)
    #expect(talk.ended[id] == .success(.relays([two])))
    for (name, result) in [("b", "null"), ("c", "[]"), ("d", "none")] {
      let id = talk.ask(.relays, name)
      try talk.answer(name, result)
      #expect(talk.ended[id] == .success(.relays([])))
    }
    // What is asked now goes where the signer listens.
    talk.feed(.relays([two]))
    let asked = talk.sent.count
    talk.ask(.sign(draft), "e")
    #expect(talk.sent.count == asked)
    talk.feed(.served(two))
    #expect(talk.sent.last?.relays == [two])
  }

  @Test func readsOldAndNewPrivateLists() throws {
    var talk = Talk()
    talk.feed(.served(one))
    talk.ask(.decrypt("abc", from: account.publicKey))
    talk.ask(.decrypt("abc?iv=def", from: account.publicKey), "b")
    #expect(try talk.message(0)["method"] as? String == "nip44_decrypt")
    #expect(try talk.message(1)["method"] as? String == "nip04_decrypt")
    #expect(try talk.message(1)["params"] as? [String] == [account.publicKey.hex, "abc?iv=def"])
  }

  /// Signers say in their own words that a text is damaged. Only that is a verdict: a message given up for anything
  /// else would be lost.
  @Test(arguments: [
    ("invalid MAC", true), ("Failed to decrypt", true), ("could not decrypt message", true), ("invalid payload", true),
    ("invalid base64", true), ("user rejected", false), ("Not authorized to decrypt", false),
    ("cannot decrypt: no permission", false), ("unknown method nip44_decrypt", false), ("error", false), ("", false),
    ("machine is busy", false),
  ])
  func tellsDamageFromARefusal(words: String, isUnreadable: Bool) {
    #expect(SignerFailure.refused(words).saysUnreadable == isUnreadable)
  }
}

/// The signer is another app on this device (docs/spec.md, "Signing in").
struct SignerOnThisDeviceTests {
  private let here = RelayURL("wss://" + "127.0.0.1:4848")

  /// Its user has the question on the screen: a second one would ask them twice for one signature.
  @Test func getsTheSameEventAgainAsLongAsItKnowsIt() throws {
    var talk = Talk(relays: [here])
    talk.feed(.served(here))
    let id = talk.ask(.connect(ConnectionSecret("open-sesame")))
    for seconds: Int64 in [20, 40, 60, 80] {
      talk.feed(.unserved(here))
      talk.now = .seconds(seconds)
      talk.feed(.served(here))
    }
    #expect(talk.sent.count == 5 && Set(talk.sent.map(\.outgoing)).count == 1)
    // Away for so long that a signer refuses the old event.
    talk.feed(.paused)
    talk.feed(.unserved(here))
    talk.now = .seconds(360)
    talk.feed(.resumed)
    talk.feed(.served(here))
    #expect(try talk.sent.last?.outgoing.attempt == 2 && talk.message(5)["method"] as? String == "get_public_key")
    #expect(talk.ended[id] == nil)
  }

  @Test func saysWhatIsWrongWithIt() throws {
    var talk = Talk(relays: [here])
    let unreached = talk.ask(.sign(draft), "unreached")
    try talk.expire()
    #expect(talk.failure(unreached) == .notRunning && talk.now == .seconds(10))
    talk.feed(.served(here))
    let connect = talk.ask(.connect(ConnectionSecret("open-sesame")), "connect")
    talk.feed(.notTaken(connect, by: here))
    #expect(talk.failure(connect) == .addressNotTaken)
    let later = talk.ask(.sign(draft), "later")
    talk.feed(.notTaken(later, by: here))
    #expect(talk.failure(later) == .notListed)
  }
}
