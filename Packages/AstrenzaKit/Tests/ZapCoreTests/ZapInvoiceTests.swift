import Foundation
import NostrCrypto
import NostrKit
import NostrTestSupport
import Testing

@testable import ZapCore

private let now: Int64 = 1_700_000_000
private let preimage = String(repeating: "1", count: 64)

struct ZapInvoiceTests {
  private let request = TestSigner(label: "zap-sender").sign(createdAt: now, kind: 9_734, content: "well said")

  private func answer(_ change: (inout Bolt11.MadeUp) -> Void = { _ in }) -> Data {
    var invoice = Bolt11.MadeUp(
      millisatoshis: 21_000, createdAt: now, description: request.rawJSONString, preimage: preimage)
    change(&invoice)
    return Data(#"{"pr":"\#(invoice.text)","routes":[],"verify":"https://pay.example.com/verify/1"}"#.utf8)
  }

  private func refusal(_ answer: Data, at time: Int64 = now) -> ZapInvoice.Refusal? {
    do {
      _ = try ZapInvoice(answer: answer, amount: 21_000, request: request, now: time)
      return nil
    } catch {
      return error
    }
  }

  @Test func passesOnlyWhatWasAskedFor() throws {
    let invoice = try ZapInvoice(answer: answer(), amount: 21_000, request: request, now: now)
    #expect(invoice.bolt11.amount == 21_000 && invoice.verify?.host() == "pay.example.com")
    #expect(refusal(answer { $0.prefix = "lnbc220n" }) == .wrongAmount)
    #expect(refusal(answer { $0.prefix = "lnbc" }) == .wrongAmount)
    #expect(refusal(answer { $0.prefix = "lntb210n" }) == .otherNetwork)
    #expect(refusal(answer { $0.descriptionHash = String(repeating: "a", count: 64) }) == .wrongDescription)
    #expect(refusal(answer { $0.descriptionHash = nil }) == .wrongDescription)
    #expect(refusal(answer { $0.expiry = 60 }, at: now + 60) == .expired)
    #expect(refusal(answer(), at: now + 3_600) == .expired)
    #expect(refusal(Data(#"{"pr":"lnurl1abc"}"#.utf8)) == .unreadable)
    #expect(refusal(Data(#"{"status":"ERROR","reason":"too much"}"#.utf8)) == .server(.refused("too much")))
    #expect(refusal(Data("{}".utf8)) == .server(.unreadable))
  }

  /// The server's word that an invoice was paid counts only with the preimage.
  @Test func believesAPaymentOnlyWithItsPreimage() throws {
    let hash = try ZapInvoice(answer: answer(), amount: 21_000, request: request, now: now).bolt11.paymentHash
    func isPaid(_ json: String) -> Bool { ZapInvoice.isPaid(verification: Data(json.utf8), paymentHash: hash) }
    #expect(isPaid(#"{"status":"OK","settled":true,"preimage":"\#(preimage)"}"#))
    #expect(!isPaid(#"{"status":"OK","settled":true,"preimage":null}"#))
    #expect(!isPaid(#"{"status":"OK","settled":true,"preimage":"\#(String(repeating: "2", count: 64))"}"#))
    #expect(!isPaid(#"{"status":"OK","settled":false,"preimage":"\#(preimage)"}"#))
  }
}

struct ZapReceiptTests {
  private let sender = TestSigner(label: "zap-sender")
  private let provider = TestSigner(label: "zap-provider")
  private let reader = TestSigner(label: "zap-reader").publicKey
  private let post = String(repeating: "b", count: 64)
  private let address = LightningAddress("zoe@example.com")

  private func request(_ change: (inout [NostrKit.Tag]) -> Void = { _ in }, by signer: TestSigner? = nil) -> Event {
    var tags: [NostrKit.Tag] = [
      ["relays", "wss://relay.example.com"], ["amount", "21000"], ["lnurl", address?.lnurl ?? ""], ["p", reader.hex],
      ["e", post], ["k", "1"],
    ]
    change(&tags)
    return (signer ?? sender).sign(createdAt: now, kind: 9_734, tags: tags, content: "well said")
  }

  private func receipt(
    of request: Event, amount: Int64 = 21_000, by signer: TestSigner? = nil, description: String? = nil,
    _ change: (inout [NostrKit.Tag]) -> Void = { _ in }
  ) -> Event {
    let invoice = Bolt11.MadeUp(
      millisatoshis: amount, createdAt: now, description: request.rawJSONString, preimage: preimage)
    var tags: [NostrKit.Tag] = [
      ["p", reader.hex], ["e", post], ["bolt11", invoice.text], ["description", description ?? request.rawJSONString],
    ]
    change(&tags)
    return (signer ?? provider).sign(createdAt: now + 5, kind: 9_735, tags: tags, content: "")
  }

  private func counts(_ receipt: Event) throws -> Bool {
    let receiver = ZapReceiver(reader, address: try #require(address), receiptKey: provider.publicKey)
    return ZapReceipt(receipt)?.counts(for: receiver) ?? false
  }

  @Test func readsWhoPaidHowMuchForWhat() throws {
    let zap = try #require(ZapReceipt(receipt(of: request())))
    #expect(zap.sender == sender.publicKey && zap.recipient == reader && zap.amount == 21_000)
    #expect(zap.comment == "well said" && zap.post?.hex == post)
    #expect(try counts(receipt(of: request())))
    // Without what a request need not say.
    let short = request { $0.removeAll { ["amount", "lnurl", "e", "k"].contains($0.name) } }
    #expect(try counts(receipt(of: short) { $0.removeAll { $0.name == "e" } }))
  }

  /// Each of these would show a zap nobody made, or a wrong sum.
  @Test func countsNothingThatFailsOneOfTheRules() throws {
    // Another key than the receiver's server names.
    #expect(try !counts(receipt(of: request(), by: sender)))
    // Another amount than was asked for.
    #expect(try !counts(receipt(of: request(), amount: 2_100_000)))
    // An invoice made for something else.
    let other = request { $0.append(["x", "1"]) }
    #expect(try !counts(receipt(of: other, description: request().rawJSONString)))
    // A request with somebody else's name under it.
    let forged = Event(
      id: request().id, pubkey: reader, createdAt: now, kind: 9_734, tags: request().tags, content: "well said",
      sig: request().sig)
    #expect(try !counts(receipt(of: forged)))
    // One to another address of the same server, which signs with the same key: its owner paid themselves.
    let elsewhere = request { $0[2] = ["lnurl", LightningAddress("eve@example.com")?.lnurl ?? ""] }
    #expect(try !counts(receipt(of: elsewhere)))
    // One for another person or post than the receipt says, and for two at once.
    #expect(try !counts(receipt(of: request { $0[3] = ["p", sender.publicKey.hex] })))
    #expect(try !counts(receipt(of: request { $0[4] = ["e", String(repeating: "c", count: 64)] })))
    #expect(try !counts(receipt(of: request { $0.append(["p", sender.publicKey.hex]) })))
    #expect(try !counts(receipt(of: request()) { $0.append(["bolt11", $0[2].value ?? ""]) }))
  }

  /// One payment is one zap, also when its receipt came twice.
  @Test func aTotalCountsEachPaymentOnce() throws {
    let one = try #require(ZapReceipt(receipt(of: request())))
    let again = try #require(ZapReceipt(receipt(of: request()) { $0.append(["preimage", preimage]) }))
    #expect(one.id != again.id)
    let total = ZapTotal([one, again])
    #expect(total.count == 1 && total.satoshis == 21)
    #expect(ZapTotal([]).satoshis == 0)
  }
}
