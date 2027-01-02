import AlertCore
import Foundation
import NostrCrypto
import NostrKit
import NostrTestSupport
import Testing

@testable import PushCore

/// What keeps a registration going and what ends it, all of it without a signature (docs/spec.md, "Push servers").
struct PushUpkeepTests {
  private static let day: Int64 = 86_400
  private let me = TestSigner(label: "push-me")
  private let other = TestSigner(label: "push-other")
  private let people = [TestSigner(label: "push-first").publicKey, TestSigner(label: "push-second").publicKey]

  private func answer(_ status: Int, _ body: [String: PushJSON] = [:]) -> PushAnswer {
    PushAnswer(status: status, body: PushJSON.object(body).data)
  }

  private func list(_ kind: Int, at time: Int64) -> Event {
    me.sign(createdAt: time, kind: kind, tags: [], content: "")
  }

  /// A server that has everything, with the account registered there for `kinds`.
  private func registered(_ kinds: Set<AlertKind> = [.reply], agreed: Set<AlertKind> = []) throws -> PushPhone {
    let server = try PushFixtures.server {
      $0["preferences"] = [
        "categories": .list(["reply", "dm"]), "opt_in_categories": .list(["post", "zap"]), "from": .list(["all"]),
      ]
      $0["watches_external"] = true
    }
    var choices = AlertChoices()
    choices.kinds = kinds
    var phone = try PushPhone(server, me, choices: choices, agreed: agreed)
    try phone.begin()
    #expect(phone.run.phase == .done)
    return phone
  }

  private func registration(_ phone: PushPhone) throws -> PushRegistration {
    try #require(phone.record.registrations[me.publicKey])
  }

  // MARK: With the token

  @Test func isRenewedWhenHalfOfItsTimeIsOver() throws {
    let phone = try registered()
    var registration = try registration(phone)
    #expect(registration.upkeep(lists: [], people: [], at: phone.now + 14 * Self.day) == [])
    let later = phone.now + 15 * Self.day
    #expect(registration.upkeep(lists: [], people: [], at: later) == [.renew])
    let request = try #require(phone.run.order.server.request(.renew, for: registration))
    #expect(request.url.path.hasSuffix("/c3Vic2NyaXB0aW9u/renew") && request.body == Data("{}".utf8))
    #expect(request.headers["Authorization"] == "Bearer token-4")
    // Nobody answered, or something in between did: later again.
    #expect(registration.after(.renew, answer(502), at: later) == nil)
    #expect(registration.after(.renew, answer(404), at: later) == nil)
    let renewed = try PushFixtures.answer("gateway", "POST /v1/subscriptions/IHpnQwxL8iTR63g8K_wqxg/renew")
    registration = try #require(registration.after(.renew, renewed, at: later))
    #expect(registration.expiresAt == 1_767_312_000 && registration.upkeep(lists: [], people: [], at: later) == [])
    // A number no date can have is no reason to crash.
    let odd = try #require(
      registration.after(.renew, answer(200, ["expires_at": .number(.max)]), at: later))
    #expect(odd.upkeep(lists: [], people: [], at: later).isEmpty)
  }

  /// The server forgot the account, or its word for this phone counts no more. Only a tap goes on from there.
  @Test(arguments: [(404, "not_found"), (401, "invalid_token")])
  func whatTheServerForgotWaitsForATap(_ status: Int, _ word: String) throws {
    let phone = try registered()
    let refused = answer(status, ["error": .text(word)])
    let ended = try #require(try registration(phone).after(.renew, refused, at: phone.now))
    #expect(ended.hasStopped && ended.upkeep(lists: [list(3, at: phone.now)], people: people, at: .max / 2).isEmpty)
    var record = phone.record
    record.take(.registration(ended, me.publicKey))
    #expect(!record.isOn(for: me.publicKey))
    #expect(!record.needsMending(for: me.publicKey, device: nil, at: phone.now + 2 * Self.day))

    // The next registration takes its place, and the old one is ended.
    var again = try PushPhone(phone.run.order.server, me, record: record)
    try again.begin()
    #expect(again.run.phase == .done && again.record.isOn(for: me.publicKey) && again.record.leaving.isEmpty)
  }

  @Test func newerListsAreSentAndNoneTwice() throws {
    let phone = try registered([.reply, .zap])
    var registration = try registration(phone)
    let lists = [0, 3, 10_000, 10_002, 10_050].map { list($0, at: 100) }
    let due = registration.upkeep(lists: lists, people: people, at: phone.now)
    // No relays for messages, which it does not tell of, and nobody's name.
    #expect(due == lists.dropLast().map(PushUpkeep.list))
    for one in due { registration = try #require(registration.after(one, answer(204), at: phone.now)) }
    #expect(registration.upkeep(lists: lists, people: people, at: phone.now).isEmpty)
    let newer = list(3, at: 101)
    #expect(registration.upkeep(lists: [newer, lists[2]], people: [], at: phone.now) == [.list(newer)])
    // One it cannot take is not sent at every start, and one that did not arrive is.
    #expect(registration.after(.list(newer), answer(413), at: phone.now)?.lists[3] == 101)
    #expect(registration.after(.list(newer), answer(429), at: phone.now) == nil)
  }

  /// What something in between says, or a server that is full for now, is no answer to a list or to the chosen people:
  /// they would not be sent again until they change.
  @Test func onlyAKnownRefusalIsTheLastWord() throws {
    let phone = try registered(agreed: [.post])
    let registration = try registration(phone)
    let page = PushAnswer(status: 400, body: Data("<html>".utf8))
    let passing = [408, 425, 418, 403, 502].map { answer($0) } + [page, answer(503, ["error": "capacity"])]
    let final =
      ["bad_request", "relay", "too_many", "limit"].map { answer(400, ["error": .text($0)]) } + [answer(413)]
    for sent in [PushUpkeep.list(list(3, at: 100)), .people(people)] {
      for answer in passing { #expect(registration.after(sent, answer, at: phone.now) == nil, "\(answer)") }
      for answer in final { #expect(registration.after(sent, answer, at: phone.now) != nil, "\(answer)") }
    }
    // Nor does it say that there is no push server.
    #expect([408, 425].allSatisfy { answer($0).isPassing } && answer(503, ["error": "capacity"]).isPassing)
  }

  /// Whose new posts are told of goes there once the user agreed, and nowhere before.
  @Test func theChosenPeopleGoWhereItWasAgreed() throws {
    let without = try registered()
    #expect(try registration(without).upkeep(lists: [], people: people, at: without.now) == [])
    let phone = try registered(agreed: [.post])
    #expect(phone.bodies("/subscriptions").first?["preferences"]?["categories"] == ["post", "reply"])
    var registration = try registration(phone)
    #expect(registration.upkeep(lists: [], people: people, at: phone.now) == [.people(people)])
    let request = try #require(phone.run.order.server.request(.people(people), for: registration))
    #expect(request.method == .put && request.url.path.hasSuffix("/authors"))
    #expect(request.body.flatMap(PushJSON.init)?["authors"]?.texts == people.map(\.hex))
    registration = try #require(registration.after(.people(people), answer(204), at: phone.now))
    #expect(registration.upkeep(lists: [], people: people.reversed(), at: phone.now).isEmpty)
    // The last one was taken off.
    #expect(registration.upkeep(lists: [], people: [], at: phone.now) == [.people([])])
  }

  @Test func messagesBringTheirRelays() throws {
    let phone = try registered([.reply, .message], agreed: [.message])
    let body = try #require(phone.bodies("/subscriptions").first)
    #expect(body["preferences"]?["categories"] == ["dm", "reply"] && body["relays"]?["dm_relays"] == true)
    let registration = try registration(phone)
    let relays = list(10_050, at: 5)
    #expect(registration.upkeep(lists: [relays], people: [], at: phone.now) == [.list(relays)])
    let quiet = try #require(phone.run.order.server.keepQuiet(about: relays.id, registration))
    #expect(quiet.url.path.hasSuffix("/suppress") && quiet.headers["Authorization"] == "Bearer token-4")
    #expect(quiet.body.flatMap(PushJSON.init) == ["ids": .list([.text(relays.id.hex)])])
    #expect(try registered([.reply, .message]).bodies("/subscriptions").first?["relays"]?["dm_relays"] == false)
  }

  // MARK: The way back to this phone

  private func mended(_ record: PushRecord, _ change: (inout PushPhone) -> Void = { _ in }) throws -> PushPhone {
    var phone = try PushPhone(try PushFixtures.server(), me, record: record, purpose: .mend)
    phone.now += Self.day
    change(&phone)
    try phone.begin()
    #expect(phone.signed.isEmpty && phone.run.phase == .done)
    return phone
  }

  /// Once a day the bridge hears that this phone is still there, and nobody else does.
  @Test func theBridgeHearsOfThePhoneOnceADay() throws {
    let record = try registered().record
    let start: Int64 = 1_764_720_000
    #expect(!record.needsMending(for: me.publicKey, device: PushFixtures.device, at: start + Self.day - 1))
    #expect(record.needsMending(for: me.publicKey, device: PushFixtures.device, at: start + Self.day))
    #expect(record.needsMending(for: me.publicKey, device: "cd", at: start))
    let phone = try mended(record)
    #expect(phone.paths.map { $0.split(separator: "/").last } == ["token", "verify"])
    #expect(!phone.record.needsMending(for: me.publicKey, device: PushFixtures.device, at: phone.now))
  }

  /// The bridge lost the handle: the server gets another address, with the token.
  @Test func aLostHandleIsReplacedWithoutASignature() throws {
    let record = try registered().record
    let phone = try mended(record) { $0.odd = [("/token", answer(401, ["error": "auth"]))] }
    #expect(
      phone.paths.map { $0.split(separator: "/").last } == ["token", "handles", "verify", "proof", "endpoint"])
    let move = try #require(phone.sent.last)
    #expect(move.method == .put && move.headers["Authorization"] == "Bearer token-4")
    let body = try #require(move.body.flatMap(PushJSON.init))
    #expect(body["keys"] == record.keys.json && body["bridge_proof"]?["blind"]?.text != nil)
    #expect(phone.record.isOn(for: me.publicKey) && phone.record.leaving.isEmpty)
  }

  /// A server that gave up on this phone sends again, and one that changed its key gets a handle for the new one.
  @Test func aServerThatGaveUpSendsAgain() throws {
    var record = try registered().record
    let refused = answer(409, ["error": "gone"])
    let gone = try #require(record.registrations[me.publicKey]?.after(.renew, refused, at: 0))
    record.take(.registration(gone, me.publicKey))
    #expect(gone.hasStopped && record.needsMending(for: me.publicKey, device: nil, at: 0))
    let phone = try mended(record)
    #expect(phone.paths.last == "PUT /v1/subscriptions/c3Vic2NyaXB0aW9u/endpoint")
    #expect(phone.record.isOn(for: me.publicKey))

    let key = try #require(try PushFixtures.read("keys")["gateways"]?.list?.last?["vapid_public_key"])
    let server = try PushFixtures.server { $0["vapid_public_key"] = key }
    var changed = try PushPhone(server, me, record: phone.record, purpose: .mend)
    try changed.begin()
    #expect(changed.bodies("/handles").first?["vapid_public_key"] == key && changed.bodies("/endpoint").count == 1)
    #expect(changed.record.handle?.key.text == key.text && changed.signed.isEmpty)
  }

  /// Whoever has the server's old key could send to the address before. It is given back once the server has the new one,
  /// and not earlier: until then pushes come there.
  @Test func anAddressGoesBackOnceNobodySendsThere() throws {
    let record = try registered().record
    let old = try #require(record.handle)
    let key = try #require(try PushFixtures.read("keys")["gateways"]?.list?.last?["vapid_public_key"])
    let server = try PushFixtures.server { $0["vapid_public_key"] = key }
    var silent = try PushPhone(server, me, record: record, purpose: .mend)
    silent.odd = [("/endpoint", nil)]
    try silent.begin()
    #expect(silent.record.handle?.id != old.id && silent.record.unused.isEmpty)
    var moved = try PushPhone(server, me, record: silent.record, purpose: .mend)
    try moved.begin()
    let kept: PushRecord = try #require(PushRecord(stored: moved.record.stored))
    #expect(moved.run.phase == .done && kept.unused == [old])
  }

  /// The bridge would hear whose phone it is: that was said before the last tap, and has to be said before the next.
  @Test func nobodyIsNamedToTheBridgeWithoutATap() throws {
    var record = try registered().record
    record.take(.givenBack(try #require(record.handle)))
    let server = try PushFixtures.server { $0["features"] = [] }
    var phone = try PushPhone(server, me, record: record, purpose: .mend)
    try phone.begin()
    #expect(phone.bodies("/proof").isEmpty && phone.record.registrations[me.publicKey]?.status == .ended)
  }

  // MARK: The end

  /// What is not wanted any more is ended with its token, and says nobody's name until then.
  @Test func anAccountLeavesOnlyTheTokenToEndItWith() throws {
    var record = try registered().record
    let handle = try #require(record.handle)
    let isLeft = record.keepOnly([other.publicKey])
    #expect(isLeft && record.registrations.isEmpty && record.unused == [handle])
    let kept = try #require(String(data: record.stored, encoding: .utf8))
    #expect(!kept.contains(me.publicKey.hex))
    let leaving = try #require(record.leaving.first)
    let request = try #require(try PushFixtures.server().end(leaving))
    #expect(request.method == .delete && request.headers["Authorization"] == "Bearer token-4")
    #expect(!leaving.isOver(at: 1_764_720_000 + 30 * Self.day - 1) && leaving.isOver(at: 1_764_720_000 + 30 * Self.day))
    record.take(.left(leaving))
    record.take(.givenBack(handle))
    let isStillLeft = record.keepOnly([other.publicKey])
    #expect(!isStillLeft)
  }

  /// A registration no server answered to is nobody's after a launch.
  @Test func anUnansweredRegistrationDoesNotOutliveTheApp() throws {
    var phone = try PushPhone(try PushFixtures.server(), me)
    phone.odd = [("/subscriptions", nil)]
    try phone.begin()
    let isLeft = phone.record.keepOnly([me.publicKey])
    // The handle is still to be given back.
    #expect(isLeft && phone.record.registrations.isEmpty && phone.record.leaving.isEmpty)
  }
}
