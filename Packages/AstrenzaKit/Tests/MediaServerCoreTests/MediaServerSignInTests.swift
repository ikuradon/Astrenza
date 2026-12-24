import Foundation
import NostrCrypto
import NostrKit
import NostrTestSupport
import Testing

@testable import MediaServerCore

/// What is signed, and what goes with a request (docs/decisions/0010).
struct MediaServerSignInTests {
  static let account = TestSigner(label: "media-account")
  static let phone = TestSigner(label: "media-phone")
  static let now: Int64 = 1_798_095_600

  static func signIn(_ address: String = "media.example.com") throws -> MediaServerSignIn {
    MediaServerSignIn(server: try #require(MediaServerAddress(address)), key: phone.accountKey)
  }

  static func signedIn() throws -> MediaServerSignIn {
    let signIn = try signIn()
    return try #require(signIn.with(grant: account.accountKey.sign(signIn.grantDraft(now: now)), of: account.publicKey))
  }

  static func event(_ encoded: some StringProtocol) throws -> Event {
    let base64 = String(encoded).replacing("-", with: "+").replacing("_", with: "/")
    let padded = base64 + String(repeating: "=", count: (4 - base64.count % 4) % 4)
    return try Event(json: Array(try #require(Data(base64Encoded: padded))))
  }

  /// To the letter as the server reads them: the grant for ten years, the pass for a day, dated a minute back.
  @Test func aRequestCarriesThePassAndTheGrantOfTheAccount() throws {
    let signIn = try Self.signedIn()
    let headers = signIn.headers(try #require(signIn.pass(now: Self.now)))
    let authorization = try #require(headers["Authorization"])
    #expect(authorization.hasPrefix("Nostr ") && !authorization.contains("="))
    let pass = try Self.event(authorization.dropFirst("Nostr ".count))
    #expect(pass.kind == 24_242 && pass.pubkey == Self.phone.publicKey && pass.createdAt == 1_798_095_540)
    #expect(pass.tags == [["t", "get"], ["server", "media.example.com"], ["expiration", "1798182000"]])
    let grant = try Self.event(try #require(headers["Nostr-Grant"]))
    #expect(grant.kind == 24_242 && grant.pubkey == Self.account.publicKey && grant.createdAt == Self.now)
    #expect(
      grant.tags == [
        ["t", "device"], ["server", "media.example.com"], ["device", Self.phone.publicKey.hex],
        ["expiration", "2113455600"],
      ])
    #expect(grant.content == "Let this phone load pictures and link previews through media.example.com")
    #expect(EventVerifier.verify(pass).isValid && EventVerifier.verify(grant).isValid)
    // An open server never learns the account.
    let without = try Self.signIn()
    #expect(try without.headers(#require(without.pass(now: Self.now)))["Nostr-Grant"] == nil)
  }

  @Test func aNewPassIsDueWhenLessThanHalfADayIsLeft() throws {
    let pass = try #require(try Self.signIn().pass(now: Self.now))
    #expect(!pass.isDue(now: Self.now + 12 * 3_600))
    #expect(pass.isDue(now: Self.now + 12 * 3_600 + 1))
  }

  /// A signer may return anything: only this account's word for this phone and this server is kept.
  @Test func aGrantForAnotherPhoneServerOrAccountIsNotKept() throws {
    let signIn = try Self.signIn()
    let draft = signIn.grantDraft(now: Self.now)
    #expect(signIn.with(grant: try Self.phone.accountKey.sign(draft), of: Self.account.publicKey) == nil)
    let elsewhere = try Self.signIn("other.example.com").grantDraft(now: Self.now)
    #expect(signIn.with(grant: try Self.account.accountKey.sign(elsewhere), of: Self.account.publicKey) == nil)
    let anotherPhone = MediaServerSignIn(server: signIn.server)
    #expect(anotherPhone.phone != signIn.phone)
    #expect(anotherPhone.with(grant: try Self.account.accountKey.sign(draft), of: Self.account.publicKey) == nil)
  }

  @Test func nothingOfASignInIsPrinted() throws {
    let signIn = try Self.signedIn()
    let pass = try #require(signIn.pass(now: Self.now))
    let request = try #require(MediaServerRequest.status(signIn.server, signedBy: signIn.headers(pass)))
    for value in [signIn, pass, request] as [Any] {
      var dumped = ""
      dump(value, to: &dumped)
      for text in ["\(value)", String(reflecting: value), dumped] {
        #expect(text.contains("hidden") && !text.contains(Self.phone.publicKey.hex) && !text.contains("Nostr"))
      }
    }
  }

  /// The server judges by its own clock, so a phone whose clock is wrong takes the time from an answer.
  @Test func theClockIsTakenFromTheDateOfAnAnswer() {
    var clock = MediaServerClock()
    clock.heard(date: "nonsense", phone: 500)
    #expect(clock.now(500) == 500)
    clock.heard(date: "Sun, 06 Nov 1994 08:49:37 GMT", phone: 784_111_177)
    #expect(clock.now(784_111_277) == 784_111_877)
  }
}
