import AlertCore
import Foundation
import NostrCrypto
import NostrKit
import NostrTestSupport
import RelayCore
import Testing

@testable import PushCore

struct PushRunTests {
  private let me = TestSigner(label: "push-me")
  private let other = TestSigner(label: "push-other")

  private func refusal(_ status: Int, _ word: String, _ more: [String: PushJSON] = [:]) -> PushAnswer {
    PushAnswer(status: status, body: PushJSON.object(more.merging(["error": .text(word)]) { $1 }).data)
  }

  private func list(_ kind: Int, _ content: String = "") -> Event {
    me.sign(createdAt: 1_764_719_000 + Int64(kind), kind: kind, tags: [], content: content)
  }

  // MARK: All goes well

  @Test func registersStepByStep() throws {
    var choices = AlertChoices()
    (choices.kinds, choices.from) = ([.reply, .quote, .zap], .follows)
    var phone = try PushPhone(
      try PushFixtures.server(), me, choices: choices, lists: [3, 10_000, 10_002, 10_050, 0].map { list($0) })
    try phone.begin()
    #expect(phone.run.phase == .done && phone.signed.count == 1)
    #expect(
      phone.paths == [
        "POST /v1/handles", "POST /v1/handles/h-test-0001/verify", "POST /v1/handles/h-test-0001/proof",
        "POST /v1/subscriptions",
      ])
    #expect(
      phone.bodies("/handles") == [
        [
          "environment": "production", "device_token": .text(PushFixtures.device),
          "vapid_public_key": .text(phone.run.order.server.key.text),
        ]
      ])
    let body = try #require(phone.bodies("/subscriptions").first)
    #expect(body["keys"] == phone.record.keys.json)
    #expect(body["endpoint"]?.text == "https://bridge.example.org/v1/apns/production/h-test-0001")
    #expect(
      body["preferences"] == [
        "categories": ["quote", "reply"], "from": ["quote": "follows", "reply": "follows"], "public_mute_list": true,
      ])
    #expect(body["relays"] == ["attached": true, "nip65_read": false, "dm_relays": false, "fallback": false])
    #expect(body["private_mutes"] == nil)
    // Nothing for zaps and messages, which it was not asked for.
    #expect(body["lists"]?.list?.compactMap { $0["kind"]?.number } == [3, 10_000, 10_002])
    let registration = try #require(phone.record.registrations[me.publicKey])
    #expect(registration.createID == body["create_id"]?.text && registration.stored == phone.run.order.wish)
    #expect(phone.record.isOn(for: me.publicKey) && registration.token == "token-4")
  }

  /// The bridge is told a hash, and only the server what it was made of.
  @Test func theBridgeNeverHearsWhoItIs() throws {
    var phone = try PushPhone(try PushFixtures.server(), me)
    try phone.begin()
    let blind = try #require(phone.bodies("/subscriptions").first?["bridge_proof"]?["blind"]?.text)
    let hash = PushProof.recipientHash(of: me.publicKey, blind: blind)
    #expect(phone.bodies("/proof").first?["recipient_hash"]?.text == hash)
    for request in phone.sent.dropLast() {
      let all = (String(data: request.body ?? Data(), encoding: .utf8) ?? "") + "\(request.url)\(request.headers)"
      #expect(!all.contains(me.publicKey.hex) && !all.contains(blind))
    }
  }

  @Test func anOlderServerNeedsThePublicKeyAtTheBridge() throws {
    let server = try PushFixtures.server { $0["features"] = [] }
    #expect(PushFixtures.offer(server).tellsBridge)
    var phone = try PushPhone(server, me)
    try phone.begin()
    #expect(phone.bodies("/proof").first?["recipient"]?.text == me.publicKey.hex)
    #expect(phone.bodies("/subscriptions").first?["bridge_proof"]?["blind"] == nil)
  }

  // MARK: Two accounts, two servers

  @Test func accountsShareTheHandleAtOneServer() throws {
    let server = try PushFixtures.server()
    var first = try PushPhone(server, me)
    try first.begin()
    var second = try PushPhone(server, other, record: first.record)
    try second.begin()
    #expect(second.paths.map { $0.split(separator: "/").last } == ["proof", "subscriptions"])
    #expect(second.record.isOn(for: me.publicKey) && second.record.isOn(for: other.publicKey))
    let proofs = [first, second].map { $0.bodies("/proof").first?["recipient_hash"]?.text }
    #expect(proofs[0] != proofs[1])
  }

  /// The last of the others leaves while one is being turned on with their address. It keeps that, and is not taken for one
  /// that lost its way.
  @Test func whoIsOnTheWayWhenTheLastOneLeavesKeepsTheAddress() throws {
    let server = try PushFixtures.server()
    var first = try PushPhone(server, me)
    try first.begin()
    let handle = try #require(first.record.handle)
    var second = try PushPhone(server, other, record: first.record)
    second.record.take(.registration(nil, me.publicKey))
    #expect(second.record.unused == [handle])
    try second.begin()
    #expect(second.run.phase == .done && second.record.handle == handle && second.record.unused.isEmpty)
    #expect(!second.record.needsMending(for: other.publicKey, device: PushFixtures.device, at: second.now))
    second.record.take(.registration(nil, other.publicKey))
    #expect(second.record.unused == [handle])
  }

  /// No key, secret or address that two servers could compare.
  @Test func eachServerGetsItsOwnKeysAndHandle() throws {
    var (one, two) = (
      try PushPhone(try PushFixtures.server(), me), try PushPhone(try PushFixtures.server("push.example.net"), me)
    )
    try one.begin()
    try two.begin()
    let keys = [one, two].map { $0.bodies("/subscriptions").first?["keys"] }
    #expect(keys[0]?["p256dh"] != keys[1]?["p256dh"] && keys[0]?["auth"] != keys[1]?["auth"])
    let asked = [one, two].map { $0.bodies("/handles").first?["vapid_public_key"] }
    #expect(asked[0] != asked[1] && two.paths.first == "POST /v1/handles")
  }

  /// What one registration came to does not undo another's, which ended while a signer was waited for.
  @Test func aSlowSignerDoesNotUndoAnotherRegistration() throws {
    let server = try PushFixtures.server()
    var slow = try PushPhone(server, me)
    slow.waitsForSigner = true
    try slow.begin()
    var quick = try PushPhone(server, other, record: slow.record)
    try quick.begin()
    #expect(quick.run.phase == .done && slow.run.phase == .working(.signature))
    (slow.record, slow.waitsForSigner) = (quick.record, false)
    try slow.answerSigner()
    #expect(slow.run.phase == .done && slow.record.registrations.count == 2)
  }

  // MARK: What goes wrong

  /// Each step says which one it was, and a second try goes through.
  @Test(arguments: PushRun.Step.allCases.filter { $0 != .activation })
  func aStepThatFailsIsNamedAndCanBeTriedAgain(_ step: PushRun.Step) throws {
    var phone = try PushPhone(try PushFixtures.server(), me)
    let problem: PushRun.Problem
    switch step {
    case .permission: (phone.mayNotify, problem) = (false, .notAllowed)
    case .device: (phone.device, problem) = (nil, .noDevice)
    case .handle: (phone.odd, problem) = ([("/handles", nil)], .silence)
    case .code: (phone.odd, problem) = ([("/verify", nil)], .silence)
    case .proof: (phone.odd, problem) = ([("/proof", PushAnswer(status: 200, body: Data()))], .nonsense)
    case .signature: (phone.signs, problem) = (false, .notSigned)
    case .registration, .activation: (phone.odd, problem) = ([("/subscriptions", nil)], .silence)
    }
    try phone.begin()
    #expect(phone.run.phase == .failed(step, problem))
    (phone.mayNotify, phone.device, phone.signs, phone.codes) = (true, PushFixtures.device, true, ["right", "right"])
    try phone.begin()
    #expect(phone.run.phase == .done)
  }

  /// What a signer returns is checked: something else than was asked for is never sent.
  @Test func anotherSignatureIsNotSent() throws {
    var phone = try PushPhone(try PushFixtures.server(), me)
    phone.waitsForSigner = true
    try phone.begin()
    #expect(phone.run.phase == .working(.signature))
    try phone.step(.signed(me.sign(createdAt: 0, kind: 27_235, content: "")))
    #expect(phone.run.phase == .failed(.signature, .notSigned) && phone.bodies("/subscriptions").isEmpty)
  }

  /// The server registered the account, and its answer got lost: the same name is sent again, and what it has counts.
  @Test func aLostAnswerIsNotASecondRegistration() throws {
    var phone = try PushPhone(try PushFixtures.server(), me)
    phone.odd = [("/subscriptions", nil)]
    try phone.begin()
    #expect(phone.run.phase == .failed(.registration, .silence) && !phone.record.isOn(for: me.publicKey))
    // The app was quit meanwhile, and the Keychain is all there is.
    let kept: PushRecord = try #require(PushRecord(stored: phone.record.stored))
    var later = try PushPhone(try PushFixtures.server(), me, record: kept)
    later.created = 200
    try later.begin()
    let names = (phone.bodies("/subscriptions") + later.bodies("/subscriptions")).map { $0["create_id"]?.text }
    #expect(names.count == 2 && names[0] != nil && names[0] == names[1])
    let registration = try #require(later.record.registrations[me.publicKey])
    #expect(later.run.phase == .done && registration.stored?.kinds == [.reply])
    // The page shows that this is less than the user chose.
    #expect(PushFixtures.offer(try PushFixtures.server()).differs(from: registration))
  }

  @Test func aRefusedSignatureIsMadeAgainOnceWithTheServersTime() throws {
    var phone = try PushPhone(try PushFixtures.server(), me)
    phone.odd = [("/subscriptions", refusal(401, "auth", ["time": .number(1_764_999_999)]))]
    try phone.begin()
    #expect(phone.run.phase == .done && phone.signed.map(\.createdAt) == [1_764_720_000, 1_764_999_999])

    var stubborn = try PushPhone(try PushFixtures.server(), me)
    stubborn.odd = Array(repeating: ("/subscriptions", refusal(401, "auth")), count: 3)
    try stubborn.begin()
    #expect(stubborn.signed.count == 2)
    #expect(stubborn.run.phase == .failed(.registration, .refused(refusal(401, "auth").refusal)))
  }

  /// iOS is free to bring the code before the bridge's answer, or one of an earlier try.
  @Test func codesComeInAnyOrder() throws {
    let bridge = { try PushFixtures.answer("bridge", $0) }
    var early = try PushPhone(try PushFixtures.server(), me)
    _ = early.run.step(.begin, now: 0)
    _ = early.run.step(.permission(true), now: 0)
    _ = early.run.step(.device(PushFixtures.device), now: 0)
    #expect(early.run.step(.code("early"), now: 0).isEmpty)
    _ = early.run.step(.answer(try bridge("POST /v1/handles")), now: 0)
    #expect(early.run.phase == .working(.code))

    var late = try PushPhone(try PushFixtures.server(), me)
    late.codes = ["of an earlier try", "right"]
    try late.begin()
    #expect(
      late.run.phase == .done && late.bodies("/verify").map { $0["code"]?.text } == ["of an earlier try", "right"])

    var wrong = try PushPhone(try PushFixtures.server(), me)
    wrong.codes = Array(repeating: "wrong", count: 9)
    try wrong.begin()
    #expect(wrong.bodies("/verify").count == 3 && !wrong.record.isOn(for: me.publicKey))
  }

  @Test func aHandleTheBridgeForgotIsMadeAnew() throws {
    let server = try PushFixtures.server()
    var phone = try PushPhone(server, me)
    try phone.begin()
    var again = try PushPhone(server, other, record: phone.record)
    again.odd = [("/proof", refusal(409, "unverified")), ("/token", refusal(410, "revoked"))]
    try again.begin()
    #expect(again.run.phase == .done)
    #expect(
      again.paths.map { $0.split(separator: "/").last } == [
        "proof", "token", "handles", "verify", "proof", "subscriptions",
      ])
  }

  /// Apple gave the app another name: the bridge has to hear of it before a server is told of the handle.
  @Test func anotherDeviceTokenIsVerifiedFirst() throws {
    let server = try PushFixtures.server()
    var phone = try PushPhone(server, me)
    try phone.begin()
    var again = try PushPhone(server, other, record: phone.record)
    again.device = String(repeating: "cd", count: 32)
    try again.begin()
    #expect(again.run.phase == .done)
    #expect(again.paths.map { $0.split(separator: "/").last } == ["token", "verify", "proof", "subscriptions"])
  }

  /// A follow list of thousands does not fit beside the rest: each list goes by itself afterwards, without another
  /// signature.
  @Test func listsThatAreTooLargeGoAlone() throws {
    let lists = [list(3, String(repeating: "x", count: 3_000)), list(10_002)]
    let server = try PushFixtures.server { $0["limits"] = ["max_body_bytes": .number(4_096)] }
    var phone = try PushPhone(server, me, lists: lists)
    try phone.begin()
    #expect(phone.run.phase == .done && phone.signed.count == 1)
    #expect(phone.bodies("/subscriptions").first?["lists"] == nil)
    let registration = try #require(phone.record.registrations[me.publicKey])
    #expect(registration.upkeep(lists: lists, people: [], at: phone.now) == lists.map(PushUpkeep.list))
    let alone = try #require(server.request(.list(lists[0]), for: registration))
    #expect(alone.url.path == "/v1/subscriptions/c3Vic2NyaXB0aW9u/lists")
    #expect(alone.headers["Authorization"] == "Bearer token-4")

    var surprised = try PushPhone(try PushFixtures.server(), me, lists: lists)
    surprised.odd = [("/subscriptions", refusal(413, "too_large"))]
    try surprised.begin()
    #expect(surprised.run.phase == .done && surprised.signed.count == 2)
    #expect(surprised.bodies("/subscriptions").map { $0["lists"] != nil } == [true, false])
  }

  /// A server that does not know the bridge sends a code first, by a push somebody else opens.
  @Test func aServerMayWaitForItsFirstPush() throws {
    var members: [String: PushJSON] = [
      "id": "c3Vic2NyaXB0aW9u", "status": "pending_activation", "generation": .number(1), "token": "secret",
    ]
    members["preferences"] = ["categories": ["reply"]]
    var phone = try PushPhone(try PushFixtures.server(), me)
    phone.odd = [("/subscriptions", PushAnswer(status: 201, body: PushJSON.object(members).data))]
    try phone.begin()
    #expect(phone.run.phase == .working(.activation))
    #expect(phone.record.registrations[me.publicKey]?.status == .waiting)
    try phone.step(.activation("code", id: "another"))
    #expect(phone.run.phase == .working(.activation))
    try phone.step(.activation("code", id: "c3Vic2NyaXB0aW9u"))
    #expect(phone.run.phase == .done && phone.bodies("/activate") == [["code": "code"]])
    #expect(phone.record.registrations[me.publicKey]?.status == .active)
  }
}

// MARK: - Save

extension PushRunTests {
  @Test func saveChangesOnlyWhatIsToldOf() throws {
    let server = try PushFixtures.server()
    var phone = try PushPhone(server, me)
    try phone.begin()
    var choices = AlertChoices()
    choices.kinds = [.reaction]
    var save = try PushPhone(server, me, record: phone.record, choices: choices, purpose: .change)
    try save.begin()
    #expect(save.run.phase == .done && save.paths == ["PATCH /v1/subscriptions/c3Vic2NyaXB0aW9u"])
    #expect(save.signed.count == 1 && save.sent.first?.body.flatMap(PushJSON.init)?["generation"] == .number(2))
    let registration = try #require(save.record.registrations[me.publicKey])
    #expect(registration.stored?.kinds == [.reaction] && registration.token == "token-4")

    // The server forgot the account: nothing is made anew without another tap.
    var gone = try PushPhone(server, me, record: save.record, purpose: .change)
    gone.odd = [("/c3Vic2NyaXB0aW9u", refusal(404, "not_found"))]
    try gone.begin()
    #expect(!gone.record.isOn(for: me.publicKey) && gone.record.registrations[me.publicKey]?.hasStopped == true)
  }

  /// Nothing is left that it could tell of. It hears that too, or it would go on with what was chosen before.
  @Test func saveSaysThatNothingIsLeft() throws {
    let server = try PushFixtures.server()
    var phone = try PushPhone(server, me)
    try phone.begin()
    var choices = AlertChoices()
    choices.kinds = []
    var save = try PushPhone(server, me, record: phone.record, choices: choices, purpose: .change)
    try save.begin()
    #expect(save.sent.first?.body.flatMap(PushJSON.init)?["preferences"]?["categories"] == [])
    let registration = try #require(save.record.registrations[me.publicKey])
    #expect(save.run.phase == .done && !PushFixtures.offer(server, choices).differs(from: registration))
  }
}
