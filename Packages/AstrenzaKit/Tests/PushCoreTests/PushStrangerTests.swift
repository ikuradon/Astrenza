import AlertCore
import Dispatch
import Foundation
import NostrKit
import NostrTestSupport
import Synchronization
import Testing

@testable import PushCore

/// What a server, a bridge or something between may answer, and what it cannot bring about by that (docs/spec.md, "Push
/// servers").
struct PushStrangerTests {
  private static let subscription = "c3Vic2NyaXB0aW9u"
  private let me = TestSigner(label: "push-me")
  private let other = TestSigner(label: "push-other")
  private let people = [TestSigner(label: "push-first").publicKey]

  private func answer(_ status: Int, _ body: [String: PushJSON]) -> PushAnswer {
    PushAnswer(status: status, body: PushJSON.object(body).data)
  }

  /// A server with everything there is, and its answer to a registration.
  private func server() throws -> PushServerDocument {
    try PushFixtures.server {
      $0["preferences"] = ["categories": .list(["reply", "dm"]), "opt_in_categories": .list(["post"])]
      $0["watches_external"] = true
    }
  }

  private func registered(
    _ status: Int = 201, _ categories: [PushJSON] = ["reply"], _ more: [String: PushJSON] = [:]
  ) -> PushAnswer {
    let usual: [String: PushJSON] = [
      "id": .text(Self.subscription), "token": "token", "status": "active", "generation": .number(1),
      "preferences": ["categories": .list(categories)],
    ]
    return answer(status, usual.merging(more) { $1 })
  }

  private func phone(
    _ answers: [PushAnswer?], record: PushRecord? = nil, agreed: Set<AlertKind> = [],
    purpose: PushRun.Purpose = .register
  ) throws -> PushPhone {
    var choices = AlertChoices()
    choices.kinds = [.reply]
    var phone = try PushPhone(
      try server(), me, record: record, choices: choices, agreed: agreed, purpose: purpose)
    phone.odd = answers.map { (purpose == .change ? Self.subscription : "/subscriptions", $0) }
    try phone.begin()
    return phone
  }

  /// A thousand bytes of brackets need more stack than a thread in the background has.
  @Test func bracketsWithoutEndAreNoAnswer() {
    let texts = [
      String(repeating: "[", count: 500) + String(repeating: "]", count: 500),
      String(repeating: #"{"a":"#, count: 500) + "1" + String(repeating: "}", count: 500),
      #"{"lists":[{"tags":[["p"]]}]}"#,
    ]
    let isRead = Mutex<[Bool]>([])
    let done = DispatchSemaphore(value: 0)
    let thread = Thread {
      let read = texts.map { PushAnswer(status: 200, body: Data($0.utf8)).json != nil }
      isRead.withLock { $0 = read }
      done.signal()
    }
    thread.stackSize = 512 * 1_024
    thread.start()
    done.wait()
    #expect(isRead.withLock { $0 } == [false, false, true])
  }

  /// A time, a number of settings and an end that no clock and no counter reaches.
  @Test(arguments: [Int64.min, .max])
  func aNumberNobodyCanCountWithIsNoReasonToCrash(_ number: Int64) throws {
    let signed = try phone([answer(401, ["error": "auth", "time": .number(number)])])
    #expect(signed.run.phase == .done && signed.signed.count == 2)

    let odd = try phone([registered(201, ["reply"], ["generation": .number(number)])])
    for first in [nil, answer(409, ["error": "generation", "generation": .number(number)])] {
      let saved = try phone([first].compactMap(\.self), record: odd.record, purpose: .change)
      #expect(saved.run.phase == .done)
    }
  }

  /// The chosen people and the relays for messages are only handed over for what the account signed for. The page shows
  /// that the server has something else.
  @Test(arguments: [200, 201])
  func whatAServerSaysItStoredIsNoYes(_ status: Int) throws {
    let phone = try phone([registered(status, ["dm", "post", "reply"])])
    let kept: PushRecord = try #require(PushRecord(stored: phone.record.stored))
    let registration = try #require(kept.registrations[me.publicKey])
    let relays = me.sign(createdAt: phone.now, kind: 10_050, tags: [], content: "")
    #expect(registration.agreed.isEmpty && registration.stored?.kinds == [.message, .post, .reply])
    #expect(registration.upkeep(lists: [relays], people: people, at: phone.now).isEmpty)
    var choices = AlertChoices()
    choices.kinds = [.reply]
    #expect(PushFixtures.offer(try server(), choices).differs(from: registration))
  }

  /// It counts from the tap on, also when the server's answer gets lost.
  @Test func aYesThatIsTakenBackHandsNothingOver() throws {
    let agreed = try phone([registered(201, ["post", "reply"])], agreed: [.post])
    let before = try #require(agreed.record.registrations[me.publicKey])
    #expect(before.agreed == [.post] && before.upkeep(lists: [], people: people, at: 0) == [.people(people)])
    let saved = try phone([nil], record: agreed.record, purpose: .change)
    let registration = try #require(saved.record.registrations[me.publicKey])
    #expect(saved.run.phase == .failed(.registration, .silence))
    #expect(registration.agreed.isEmpty && registration.upkeep(lists: [], people: people, at: 0).isEmpty)
  }

  /// The tap on "Turn on again" goes wrong, and the app is ended. The registration comes back by itself then, and the yes
  /// does not come with it.
  @Test(arguments: [PushRun.Step.device, .registration])
  func aYesTakenBackStaysAwayWhenTheRegistrationComesBack(_ step: PushRun.Step) throws {
    var record = try phone([registered(201, ["post", "reply"])], agreed: [.post]).record
    let on = try #require(record.registrations[me.publicKey])
    record.take(.registration(on.after(.renew, answer(409, ["error": "gone"]), at: 0), me.publicKey))
    var again = try PushPhone(try server(), me, record: record)
    if step == .device { again.device = nil } else { again.odd = [("/subscriptions", nil)] }
    try again.begin()
    #expect(again.run.phase == .failed(step, step == .device ? .noDevice : .silence))

    let kept: PushRecord = try #require(PushRecord(stored: again.record.stored))
    var mended = try PushPhone(try server(), me, record: kept, purpose: .mend)
    try mended.begin()
    let registration = try #require(mended.record.registrations[me.publicKey])
    #expect(registration.status == .active && registration.agreed.isEmpty)
    #expect(registration.upkeep(lists: [], people: people, at: mended.now).isEmpty)
  }

  /// A page of something between knows nothing of a registration or a handle. Each of the two has words of its own.
  @Test func onlyTheProtocolsWordsEndSomething() throws {
    let silent = [401, 403, 404, 410, 503].map { PushAnswer(status: $0, body: Data("<html>".utf8)) }
    #expect(silent.allSatisfy { !$0.isEnded && !$0.isHandedBack })
    // It may have given out another token, in an answer that got lost.
    #expect(!answer(401, ["error": "invalid_token"]).isEnded)
    #expect(answer(404, ["error": "not_found"]).isEnded && PushAnswer(status: 204, body: Data()).isEnded)
    for word in ["auth", "revoked"] {
      #expect(try PushFixtures.errors("bridge", word).allSatisfy(\.isHandedBack))
    }

    // Nor does the phone ask for another handle then, or take the registration for gone.
    let on = try phone([registered()])
    var mending = try PushPhone(try server(), me, record: on.record, purpose: .mend)
    (mending.now, mending.odd) = (on.now + 86_400, [("/token", silent[2])])
    try mending.begin()
    #expect(mending.record.handle == on.record.handle && mending.record.unused.isEmpty)
    // Many write the status' name where the protocol has its word.
    for page in [silent[2], answer(404, ["error": "Not Found"]), answer(410, ["error": "Gone"])] {
      #expect(try phone([page], record: on.record, purpose: .change).record.isOn(for: me.publicKey))
    }
  }

  /// This phone would else go on telling it that it is over, for as long as the server likes.
  @Test func noServerNamesAnEndBeyondAYear() throws {
    let phone = try phone([registered(201, ["reply"], ["expires_at": .number(.max)])])
    var record = phone.record
    record.take(.registration(nil, me.publicKey))
    let leaving = try #require(record.leaving.first)
    #expect(!leaving.isOver(at: phone.now + 364 * 86_400) && leaving.isOver(at: phone.now + 365 * 86_400))
  }

  /// A server that did not confirm the end still has the keys and the address of the account that left.
  @Test func whoComesAfterAnAccountThatLeftIsNotKnownByItsKeys() throws {
    var record = try phone([registered()]).record
    let (keys, handle) = (record.keys.json, try #require(record.handle))
    record.renewKeys()
    #expect(record.keys.json == keys)
    record.take(.registration(nil, me.publicKey))
    record.renewKeys()
    #expect(record.handle == nil && record.unused == [handle] && record.leaving.count == 1)
    var next = try PushPhone(try server(), other, record: record)
    // Its answer gets lost: the server may have the new ones by now, and the next try sends the same.
    next.odd = [("/subscriptions", nil)]
    try next.begin()
    let sent = try #require(next.bodies("/subscriptions").first?["keys"])
    #expect(sent != keys && next.paths.first == "POST /v1/handles")
    next.record.renewKeys()
    #expect(next.record.keys.json == sent)
  }
}
