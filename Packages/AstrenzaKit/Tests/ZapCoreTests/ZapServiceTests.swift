import Foundation
import NostrCrypto
import NostrKit
import NostrTestSupport
import Testing

@testable import ZapCore

private let key = TestSigner(label: "zap-provider").publicKey

private func document(_ changes: [String: Any?] = [:]) throws -> Data {
  var fields: [String: Any] = [
    "tag": "payRequest", "callback": "https://pay.example.com/zap?user=1", "minSendable": 1_000,
    "maxSendable": 100_000_000, "metadata": "[]", "allowsNostr": true, "nostrPubkey": key.hex,
  ]
  for (name, value) in changes { fields[name] = value }
  return try JSONSerialization.data(withJSONObject: fields)
}

struct LightningAddressTests {
  @Test func readsANameAndAnEncodedPage() throws {
    let named = try #require(LightningAddress(" Zoe+tips@Example.com\n"))
    #expect(named.text == "zoe+tips@example.com")
    #expect(named.url.absoluteString == "https://example.com/.well-known/lnurlp/zoe+tips")
    let encoded = try #require(LightningAddress(named.lnurl.uppercased()))
    #expect(encoded.url == named.url && encoded.text == "example.com" && encoded.isSamePage(as: named))
  }

  @Test func takesTheProfilesFirstUsableOne() {
    #expect(LightningAddress(profile: #"{"lud16":"zoe@example.com","lud06":"x"}"#)?.text == "zoe@example.com")
    // Written into the other field, as some clients do.
    #expect(LightningAddress(profile: #"{"lud16":"","lud06":"zoe@example.com"}"#)?.text == "zoe@example.com")
    #expect(LightningAddress(profile: #"{"name":"zoe"}"#) == nil && LightningAddress(profile: "[]") == nil)
  }

  /// Nothing in a profile leads the app into the local network, or to an address without TLS.
  @Test(arguments: [
    "zoe@localhost", "zoe@192.168.0.1", "zoe@wallet.local", "zoe@example.com/path", "zoe@a@example.com", "@example.com",
    "zo e@example.com", "zoe@example.com?x=1", "example.com", "nsec@", "zoe@abcdefg.onion",
  ])
  func refusesWhatIsNoPublicAddress(text: String) {
    #expect(LightningAddress(text) == nil)
  }

  @Test func refusesAnEncodedPageThatMayNotBeAsked() throws {
    for page in ["http://example.com/pay", "https://127.0.0.1/pay", "https://user:pass@example.com/pay"] {
      #expect(LightningAddress(Bech32.encode(hrp: "lnurl", data: Array(page.utf8))) == nil)
    }
  }
}

struct ZapServiceTests {
  @Test func readsWhatAZapNeeds() throws {
    let service = try ZapService(document: try document())
    #expect(service.receiptKey == key && service.satoshis == 1..<100_001)
    let odd = try ZapService(document: try document(["minSendable": 1_001, "maxSendable": 5_999.0]))
    #expect(odd.satoshis == 2..<6)
    // A number no payment reaches counts as the largest there is.
    #expect(try ZapService(document: try document(["maxSendable": 1e300])).maximum == .max)
  }

  @Test func saysWhyThereIsNoZap() throws {
    func refusal(_ changes: [String: Any?]) throws -> ZapServiceRefusal? {
      let document = try document(changes)
      do {
        _ = try ZapService(document: document)
        return nil
      } catch {
        return error
      }
    }
    #expect(try refusal(["allowsNostr": nil]) == .takesNoZaps)
    #expect(try refusal(["nostrPubkey": "nonsense"]) == .takesNoZaps)
    #expect(try refusal(["payerData": ["email": ["mandatory": true]]]) == .wantsPayerData)
    #expect(try refusal(["payerData": ["name": ["mandatory": false]]]) == nil)
    #expect(try refusal(["callback": "https://10.0.0.1/pay"]) == .unreadable)
    #expect(try refusal(["callback": "http://pay.example.com"]) == .unreadable)
    #expect(try refusal(["minSendable": 5_000, "maxSendable": 1_000]) == .unreadable)
    #expect(try refusal(["tag": "withdrawRequest"]) == .unreadable)
    #expect(try refusal(["status": "ERROR", "reason": "no\nsuch\u{202E} user"]) == .refused("no such\u{FFFD} user"))
    #expect(throws: ZapServiceRefusal.unreadable) { try ZapService(document: Data("<html>".utf8)) }
  }

  /// The server hashes what it reads out of the address, so every character has to come out again.
  @Test func theAddressForAnInvoiceCarriesTheRequestAsItIs() throws {
    let service = try ZapService(document: try document())
    let address = try #require(LightningAddress("zoe@example.com"))
    let request = TestSigner(label: "zap-sender").sign(
      createdAt: 1_700_000_000, kind: 9_734, tags: [["p", key.hex]], content: "a+b & c=d #é 100%?")
    let url = try #require(service.invoiceURL(amount: 21_000, request: request, address: address))
    #expect(url.absoluteString.hasPrefix("https://pay.example.com/zap?user=1&amount=21000&nostr=%7B%22id%22"))
    #expect(!url.absoluteString.contains("+"))
    let items = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
    #expect(items.first { $0.name == "nostr" }?.value == request.rawJSONString)
    #expect(items.first { $0.name == "lnurl" }?.value == address.lnurl)
  }
}
