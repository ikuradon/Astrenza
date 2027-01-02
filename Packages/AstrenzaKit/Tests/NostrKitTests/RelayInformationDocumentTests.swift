import Foundation
import Testing

@testable import NostrKit

struct RelayInformationDocumentTests {
  static func read(_ text: String) throws -> RelayInformationDocument {
    try RelayInformationDocument(json: Array(text.utf8))
  }

  @Test func readsTheLimitationAndSupportedNIPs() throws {
    let document = try Self.read(
      """
      {"name":"example","supported_nips":[1,11,42,"x"],"limitation":{"max_subscriptions":20,"max_filters":10,
      "max_limit":500,"max_message_length":131072,"auth_required":false,"payment_required":true,
      "restricted_writes":true,"max_event_tags":2000}}
      """)
    #expect(
      document
        == RelayInformationDocument(
          maxSubscriptions: 20, maxFilters: 10, maxLimit: 500, maxMessageLength: 131_072, authRequired: false,
          paymentRequired: true, restrictedWrites: true, supportedNIPs: [1, 11, 42]))
  }

  /// Pages are kept for a day, so one from before the app read these has to come back too.
  @Test func readsThePushServerAndNIPsWithALetter() throws {
    let text = #"{"supported_nips":[1,"9a","x","9A","11",{}],"push_gateway":"https://push.example.com"}"#
    let document = try Self.read(text)
    #expect(document.letteredNIPs == ["9a"] && document.supportedNIPs == [1])
    #expect(document.pushGateway == "https://push.example.com")
    #expect(try Self.read(#"{"push_gateway":7}"#).pushGateway == nil)
    let old = #"{"authRequired":false,"paymentRequired":false,"restrictedWrites":false,"supportedNIPs":[1]}"#
    let kept = try JSONDecoder().decode(RelayInformationDocument.self, from: Data(old.utf8))
    #expect(kept == RelayInformationDocument(supportedNIPs: [1]))
  }

  /// Some relays name their prices and leave the limitation out, or say no there.
  @Test func namedFeesCountAsPayment() throws {
    let limitation = #""limitation":{"payment_required":false}"#
    let fees = #""fees":{"admission":[{"amount":1000,"unit":"msats"}]}"#
    #expect(try Self.read("{\(limitation),\(fees)}").paymentRequired)
    #expect(try Self.read("{\(fees),\(limitation)}").paymentRequired)
    #expect(try !Self.read(#"{"fees":{"admission":[],"publication":7}}"#).paymentRequired)
  }

  @Test func oddFieldsReadAsAbsent() throws {
    let document = try Self.read(
      #"{"limitation":{"max_subscriptions":"20","max_filters":2.5,"max_limit":-1,"auth_required":"yes"},"supported_nips":7}"#
    )
    #expect(document == RelayInformationDocument())
  }

  @Test func aDocumentWithoutLimitationIsEmpty() throws {
    #expect(try Self.read(#"{"name":"example"}"#) == RelayInformationDocument())
  }

  @Test(arguments: ["[]", "\"text\"", "<html>", ""])
  func somethingOtherThanAnObjectFails(_ text: String) {
    #expect(throws: NostrDecodingError.self) { try Self.read(text) }
  }
}
