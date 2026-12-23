import AstrenzaCore
import Foundation
import NostrCrypto
import NostrKit
import NostrTestSupport
import RelayCore
import Testing
import WalletTestSupport
import ZapCore

@testable import WalletCore

let one = RelayURL("wss://relay.example.com/one")
let two = RelayURL("wss://relay.example.com/two")

/// A wallet's machine with its wallet beside it: a test hands the events over.
struct Bench {
  var wallet = FakeWallet(own: TestSigner(label: "wallet-own"), client: TestSigner(label: "wallet-client"))
  let connection: WalletConnection
  var machine: WalletMachine
  var now = Instant.zero
  /// What was sent, and what ended.
  var sent: [(event: Event, relay: RelayURL)] = []
  var ended: [Result<WalletAnswer, WalletFailure>] = []
  var next: Instant?

  init(_ relays: [RelayURL] = [one]) throws {
    connection = try WalletConnection(wallet.address(on: relays.map(\.string)))
    machine = WalletMachine(connection)
  }

  mutating func feed(_ input: WalletMachine.Input) throws {
    for command in machine.handle(input, now: now) {
      switch command {
      case .send(let outgoing):
        let event = try connection.event(of: outgoing, now: 1_700_000_000)
        sent.append((event, outgoing.relay))
        try feed(.made(outgoing.id, event.id))
      case .ended(_, let result): ended.append(result)
      case .schedule(let deadline): next = deadline
      }
    }
  }

  /// The relay is there and knows the wallet.
  mutating func meet(on relay: RelayURL = one) throws {
    try feed(.received(wallet.announcement(), from: relay))
    try feed(.served(relay))
  }

  mutating func wait(_ interval: Interval) throws {
    let later = now + interval
    now = later
    if let next, next <= later { try feed(.timer) }
  }

  /// The wallet gets the last request, and its answer comes back.
  mutating func answer(on relay: RelayURL = one) throws {
    let events = wallet.answers(to: try #require(sent.last).event)
    for event in events { try feed(.received(event, from: relay)) }
  }

  var outcome: PaymentOutcome? { ended.last.map(PaymentOutcome.init) }
}

/// An invoice nobody can pay.
func madeUpInvoice() throws -> ZapInvoice {
  let request = TestSigner(label: "zap-sender").sign(createdAt: 1_700_000_000, kind: 9_734, content: "")
  let invoice = Bolt11.MadeUp(
    millisatoshis: 21_000, createdAt: 1_700_000_000, description: request.rawJSONString,
    preimage: String(repeating: "1", count: 64))
  return try ZapInvoice(
    answer: Data(#"{"pr":"\#(invoice.text)"}"#.utf8), amount: 21_000, request: request, now: 1_700_000_000)
}

func madeUpPayment() throws -> ZapPayment {
  let person = TestSigner(label: "zap-reader").publicKey
  return ZapPayment(
    try madeUpInvoice(), amount: 21_000, recipient: person, post: nil,
    wallet: TestSigner(label: "wallet-own").publicKey, startedAt: 1_700_000_000)
}

struct WalletPaymentTests {
  private let id = WalletRequestID(1)

  @Test func paysOnceOnTheRelayWhereTheWalletIs() throws {
    var bench = try Bench([one, two])
    try bench.feed(.ask(id, .pay(try madeUpInvoice())))
    try bench.feed(.served(one))
    #expect(bench.sent.isEmpty)
    try bench.meet(on: two)
    try bench.feed(.received(bench.wallet.announcement(), from: one))
    #expect(bench.sent.map(\.relay) == [two])
    let event = try #require(bench.sent.first).event
    #expect(event.pubkey == bench.wallet.client.publicKey && event.kind == 23_194)
    #expect(
      event.tags == [
        ["encryption", "nip44_v2"], ["p", bench.wallet.own.publicKey.hex], ["expiration", "1700000060"],
      ])
    try bench.answer(on: two)
    #expect(bench.outcome == .paid)
    #expect(bench.wallet.paid == [try madeUpInvoice().bolt11.text] && !bench.machine.isWaiting)
  }

  /// Whatever happens to the connection, the wallet is asked to pay one time, and the app knows that it does not know.
  @Test func aPaymentIsNeverSentAgain() throws {
    var bench = try Bench([one, two])
    try bench.meet()
    try bench.feed(.ask(id, .pay(try madeUpInvoice())))
    try bench.meet(on: two)
    try bench.feed(.unserved(one))
    try bench.feed(.served(one))
    try bench.feed(.paused)
    try bench.feed(.unserved(two))
    try bench.feed(.unserved(one))
    try bench.wait(.minutes(10))
    #expect(bench.ended.isEmpty)
    try bench.feed(.resumed)
    try bench.meet(on: two)
    try bench.meet()
    try bench.wait(.seconds(15))
    #expect(bench.sent.count == 1)
    #expect(bench.outcome == .unknown(.silent))
  }

  /// The answer that came while the relay was away for a moment still counts, from any of the relays.
  @Test func anAnswerCountsAfterALostConnection() throws {
    var bench = try Bench([one, two])
    try bench.meet()
    try bench.feed(.ask(id, .pay(try madeUpInvoice())))
    try bench.feed(.unserved(one))
    try bench.meet(on: two)
    try bench.answer(on: two)
    #expect(bench.outcome == .paid)
  }

  /// Nothing went out: no money can have moved.
  @Test func aWalletThatIsNotThereWasNotPaidWith() throws {
    var bench = try Bench()
    try bench.feed(.ask(id, .pay(try madeUpInvoice())))
    try bench.wait(.seconds(25))
    #expect(bench.outcome == .notPaid(.unreachable))
    try bench.feed(.ask(WalletRequestID(2), .pay(try madeUpInvoice())))
    try bench.feed(.served(one))
    try bench.wait(.seconds(25))
    #expect(bench.outcome == .notPaid(.notThere))
    // It comes too late for both.
    try bench.meet()
    #expect(bench.sent.isEmpty)
    // The relay did not pass it on.
    try bench.feed(.ask(WalletRequestID(3), .pay(try madeUpInvoice())))
    try bench.feed(.notTaken(try #require(bench.sent.last).event.id))
    #expect(bench.outcome == .notPaid(.notTaken))
    // Left while it waited.
    try bench.feed(.ask(WalletRequestID(4), .pay(try madeUpInvoice())))
    try bench.feed(.close)
    #expect(bench.outcome == .unknown(.ended))
  }

  @Test func onlyTheWalletsOwnAnswerCounts() throws {
    var bench = try Bench()
    try bench.meet()
    try bench.feed(.ask(id, .pay(try madeUpInvoice())))
    let asked = try #require(bench.sent.last).event
    let answer = try #require(bench.wallet.answers(to: asked).first)
    // Somebody else's, and one to another request.
    let stranger = TestSigner(label: "wallet-stranger")
    try bench.feed(
      .received(stranger.sign(createdAt: 1, kind: 23_195, tags: answer.tags, content: answer.content), from: one))
    try bench.feed(
      .received(
        bench.wallet.own.sign(
          createdAt: 1, kind: 23_195, tags: [["e", String(repeating: "a", count: 64)]], content: answer.content),
        from: one))
    #expect(bench.ended.isEmpty)
    // Its own, which nobody can read: it got the request.
    try bench.feed(
      .received(
        bench.wallet.own.sign(createdAt: 1, kind: 23_195, tags: [["e", asked.id.hex]], content: "x"), from: one))
    #expect(bench.outcome == .unknown(.unreadable))
  }

  /// A no before anything began is a no. Every other error may have come after the money left.
  @Test(arguments: [
    ("INSUFFICIENT_BALANCE", "not paid"), ("QUOTA_EXCEEDED", "not paid"), ("RATE_LIMITED", "not paid"),
    ("UNAUTHORIZED", "not paid"), ("PAYMENT_FAILED", "failed"), ("INTERNAL", "unknown"), ("OTHER", "unknown"),
    ("SOMETHING_NEW", "unknown"), ("", "unknown"),
  ])
  func readsWhatAnErrorSaysOfTheMoney(code: String, outcome: String) throws {
    var bench = try Bench()
    bench.wallet.answers["pay_invoice"] = #"{"result_type":"pay_invoice","error":{"code":"\#(code)","message":"a\nb"}}"#
    try bench.meet()
    try bench.feed(.ask(id, .pay(try madeUpInvoice())))
    try bench.answer()
    let reason = WalletFailure.Reason.refused(code, "a b")
    let expected: PaymentOutcome =
      switch outcome {
      case "not paid": .notPaid(reason)
      case "failed": .failed(reason)
      default: .unknown(reason)
      }
    #expect(bench.outcome == expected)
  }

  @Test(arguments: [
    "{}", "[]", #"{"result_type":"pay_invoice","result":null}"#, #"{"result_type":"get_info","result":{}}"#,
  ])
  func anAnswerThatSaysNothingLeavesItOpen(answer: String) throws {
    var bench = try Bench()
    bench.wallet.answers["pay_invoice"] = answer
    try bench.meet()
    try bench.feed(.ask(id, .pay(try madeUpInvoice())))
    try bench.answer()
    #expect(bench.outcome == .unknown(.unreadable))
  }
}

struct WalletQuestionTests {
  private let id = WalletRequestID(1)

  /// A first wallet says nothing of how it wants to be asked: then it is NIP-04, and only for it.
  @Test(arguments: [(nil, "nip04"), ("nip04", "nip04"), ("nip04 nip44_v2", "nip44_v2")] as [(String?, String)])
  func writesInTheFormTheWalletReads(offered: String?, used: String) throws {
    var bench = try Bench()
    bench.wallet.encryption = offered
    try bench.meet()
    try bench.feed(.ask(id, .information))
    let event = try #require(bench.sent.last).event
    #expect(event.tags(named: "encryption") == [["encryption", used]])
    #expect(event.content.contains("?iv=") == (used == "nip04"))
    try bench.answer()
    guard case .success(.information(let information))? = bench.ended.last else {
      Issue.record("no information")
      return
    }
    #expect(information.name == "Example Wallet" && information.mayPay && !information.isTestNetwork)
  }

  @Test func asksNothingTheWalletDoesNotOffer() throws {
    var bench = try Bench()
    bench.wallet.methods = "get_info"
    try bench.meet()
    try bench.feed(.ask(id, .pay(try madeUpInvoice())))
    #expect(bench.outcome == .notPaid(.notOffered) && bench.sent.isEmpty)
    var other = try Bench()
    other.wallet.encryption = "nip99"
    try other.meet()
    try other.feed(.ask(id, .pay(try madeUpInvoice())))
    #expect(other.outcome == .notPaid(.unknownCipher) && other.sent.isEmpty)
  }

  /// A wallet that says "paid" shows the preimage, which it has only from whoever got the money.
  @Test(arguments: [
    #"{}"#, #"{"preimage":""}"#,
    #"{"preimage":"2222222222222222222222222222222222222222222222222222222222222222"}"#,
  ])
  func aPaymentIsPaidOnlyWithItsPreimage(result: String) throws {
    var bench = try Bench()
    bench.wallet.answers["pay_invoice"] = #"{"result_type":"pay_invoice","result":\#(result)}"#
    try bench.meet()
    try bench.feed(.ask(id, .pay(try madeUpInvoice())))
    try bench.answer()
    guard case .unknown = bench.outcome else {
      Issue.record("\(String(describing: bench.outcome))")
      return
    }
  }

  /// A question spends nothing, so it is asked again where the answer may be lost.
  @Test func asksAgainWhatSpendsNothing() throws {
    var bench = try Bench()
    try bench.meet()
    try bench.feed(.ask(id, .lookUp(try madeUpPayment())))
    for _ in 0..<5 {
      try bench.feed(.unserved(one))
      try bench.feed(.served(one))
    }
    #expect(bench.sent.count == 3)
    try bench.answer()
    #expect(bench.ended == [.success(.found(.notFound))])
  }

  @Test(arguments: [
    (#"{"state":"settled"}"#, WalletFinding.paid), (#"{"state":"pending"}"#, .open), (#"{"state":"failed"}"#, .failed),
    (#"{"state":"accepted"}"#, .open), (#"{"state":"expired"}"#, .open), (#"{"type":"outgoing"}"#, .open),
    (#"{"type":"incoming","state":"failed"}"#, .open), (#"{"settled_at":1700000001}"#, .paid),
    (#"{"settled_at":0,"preimage":""}"#, .open),
    (#"{"preimage":"1111111111111111111111111111111111111111111111111111111111111111"}"#, .paid),
    (#"{"preimage":"2222222222222222222222222222222222222222222222222222222222222222"}"#, .open),
    // Whoever made the invoice knows its preimage before anybody paid.
    (#"{"type":"incoming","preimage":"1111111111111111111111111111111111111111111111111111111111111111"}"#, .open),
  ])
  func readsWhatBecameOfAPayment(result: String, finding: WalletFinding) throws {
    var bench = try Bench()
    bench.wallet.answers["lookup_invoice"] = #"{"result_type":"lookup_invoice","result":\#(result)}"#
    try bench.meet()
    try bench.feed(.ask(id, .lookUp(try madeUpPayment())))
    try bench.answer()
    #expect(bench.ended == [.success(.found(finding))])
  }
}
