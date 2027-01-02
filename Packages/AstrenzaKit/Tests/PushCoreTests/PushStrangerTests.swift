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
}
