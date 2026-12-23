import Testing

@testable import ZapCore

/// The invoices are BOLT-11's own examples, which ask nobody for money, and ones nobody can pay (`Bolt11.MadeUp`).
struct Bolt11Tests {
  /// Of the examples: `sp`, and the payment hash 000102….
  private static let secret = "sp5zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zygs"
  private static let hash = "pp5qqqsyqcyq5rqwzqfqqqsyqcyq5rqwzqfqqqsyqcyq5rqwzqfqypq"

  @Test func readsWhatTheExamplesSay() throws {
    let donation = try Bolt11(
      "lnbc1pvjluez\(Self.secret)\(Self.hash)dpl2pkx2ctnv5sxxmmwwd5kgetjypeh2ursdae8g6twvus8g6rfwvs8qun0dfjkxaq9qrsgq357"
        + "wnc5r2ueh7ck6q93dj32dlqnls087fxdwk8qakdyafkq3yap9us6v52vjjsrvywa6rt52cm9r9zqt8r2t7mlcwspyetp5h2tztugp9lfyql")
    #expect(donation.amount == nil && donation.createdAt == 1_496_314_658)
    #expect(donation.expiresAt == 1_496_314_658 + 3_600)
    #expect(donation.paymentHash == "0001020304050607080900010203040506070809000102030405060708090102")
    #expect(donation.descriptionHash == nil)
    let coffee = try Bolt11(
      "lnbc2500u1pvjluez\(Self.secret)\(Self.hash)dq5xysxxatsyp3k7enxv4jsxqzpu9qrsgquk0rl77nj30yxdy8j9vdx85fkpmdla2087n"
        + "e0xh8nhedh8w27kyke0lp53ut353s06fv3qfegext0eh0ymjpf39tuven09sam30g4vgpfna3rh")
    #expect(coffee.amount == 250_000_000 && coffee.expiresAt == coffee.createdAt + 60)
    let list = try Bolt11(
      "lnbc20m1pvjluez\(Self.secret)\(Self.hash)hp58yjmdan79s6qqdhdzgynm4zwqd5d7xmw5fk98klysy043l2ahrqs9qrsgq7ea976txfr"
        + "aylvgzuxs8kgcw23ezlrszfnh8r6qtfpr6cxga50aj6txm9rxrydzd06dfeawfk6swupvz4erwnyutnjq7x39ymw6j38gp7ynn44")
    #expect(list.amount == 2_000_000_000)
    #expect(list.descriptionHash == "3925b6f67e2c340036ed12093dd44e0368df1b6ea26c53dbe4811f58fd5db8c1")
  }

  /// Every way an invoice says how much, and the ones that say it wrong.
  @Test(arguments: [
    ("lnbc1", Int64(100_000_000_000)), ("lnbc25m", 2_500_000_000), ("lnbc210n", 21_000), ("lnbc210000p", 21_000),
    ("lnbc", nil),
  ])
  func readsTheAmount(prefix: String, amount: Int64?) throws {
    var invoice = madeUp
    invoice.prefix = prefix
    #expect(try Bolt11(invoice.text).amount == amount)
    #expect(try Bolt11(invoice.text.uppercased()).text == invoice.text)
  }

  @Test(arguments: [
    ("lnbc2500x", Bolt11.Refusal.unreadable), ("lnbc21p", .unreadable), ("lnbc021u", .unreadable),
    ("lnbc99999999999", .unreadable), ("lntb210n", .otherNetwork), ("lnbcrt210n", .otherNetwork),
    ("lntbs210n", .otherNetwork),
  ])
  func refusesAnotherNetworkAndABrokenAmount(prefix: String, refusal: Bolt11.Refusal) {
    var invoice = madeUp
    invoice.prefix = prefix
    #expect(throws: refusal) { try Bolt11(invoice.text) }
  }

  /// A wallet that went by the other one would pay something else than was checked.
  @Test func refusesAnInvoiceThatSaysSomethingTwice() {
    let other = Bolt11.MadeUp.values(of: String(repeating: "a", count: 64))
    for field in [("p", other), ("h", other), ("d", [1, 2, 3])] as [(Character, [UInt8])] {
      var invoice = madeUp
      invoice.fields = [(field.0, field.1)]
      #expect(throws: Bolt11.Refusal.unreadable) { try Bolt11(invoice.text) }
    }
  }

  @Test func refusesATextWithOneLetterChangedOrCutOff() {
    let text = madeUp.text
    let changed = text.dropLast(20) + (text.dropLast(19).last == "q" ? "p" : "q") + text.suffix(19)
    for wrong in [String(changed), String(text.dropLast()), "", "lnbc", "https://example.com"] {
      #expect(throws: Bolt11.Refusal.unreadable) { try Bolt11(wrong) }
    }
  }

  private var madeUp: Bolt11.MadeUp {
    Bolt11.MadeUp(
      millisatoshis: 21_000, createdAt: 1_700_000_000, description: "synthetic",
      preimage: String(repeating: "1", count: 64))
  }
}
