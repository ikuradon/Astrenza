import AlertCore
import Foundation
import NostrCrypto
import NostrKit
import NostrTestSupport
import Testing

@testable import PushCore

struct PushWireTests {
  private let me = TestSigner(label: "push-me")

  /// Every error of the protocol's table and of the bridge, by its word.
  @Test func knowsEveryRefusal() throws {
    let errors = try PushFixtures.read("errors")
    let reasons = try ["gateway", "bridge"].map { side in
      try #require(errors[side]?.list).map { try PushFixtures.answer($0).refusal }
    }
    #expect(
      reasons[0].map(\.reason) == [
        .request, .request, .limit, .request, .signature, .signature, .signature, .paid, .closed, .gone, .generation,
        .gone, .request, .tooLarge, .bridge, .request, .proof, .limit, .rate, .away, .limit, .trouble,
      ])
    #expect(
      reasons[1].map(\.reason) == [
        .proof, .code, .request, .signature, .gone, .device, .request, .request, .bridgeBroken, .device, .away,
        .bridgeBroken, .gone, .tooLarge, .limit, .rate,
      ])
    #expect(reasons[0][4].time == 1_764_720_000 && reasons[0][10].generation == 3)
    #expect(reasons[0][18].retryAfter == 60)
  }

  /// Without a word it knows, the status says enough; and a page of something else between is no answer.
  @Test func goesByTheStatusOtherwise() {
    func reason(_ status: Int, _ body: String) -> PushRefusal.Reason {
      PushAnswer(status: status, body: Data(body.utf8)).refusal.reason
    }
    #expect(reason(403, "<html>") == .closed && reason(429, "") == .rate && reason(502, "") == .trouble)
    #expect(reason(418, #"{"error":"teapot"}"#) == .request)
  }

  @Test func theBridgeIsGivenAHashInTheAccountsPlace() throws {
    let blinded = try #require(try PushFixtures.read("proofs")["blinded"])
    let account = try #require(blinded["recipient"]?.text.flatMap(PublicKey.init(hex:)))
    let hash = PushProof.recipientHash(of: account, blind: try #require(blinded["blind"]?.text))
    #expect(hash == blinded["recipient_hash"]?.text)
    #expect(PushProof.newBlind() != PushProof.newBlind())
  }

  @Test func writesItsKeysAsTheProtocolDoes() throws {
    for server in try #require(try PushFixtures.read("keys")["gateways"]?.list) {
      let pair = try #require(server["private_key"]?.text.flatMap(Base64URL.decode))
      let secret = try #require(server["auth"]?.text.flatMap(Base64URL.decode))
      let keys = try #require(PushKeys(pair: pair, secret: secret))
      #expect(keys.json["p256dh"] == server["p256dh"] && keys.json["auth"] == server["auth"])
    }
    #expect(PushPoint("AAAA") == nil && Base64URL.decode("a+b/") == nil)
  }

  @Test func theSignatureIsForThisRequestAlone() throws {
    let url = try #require(URL(string: "https://push.example.com/v1/subscriptions"))
    let request = PushRequest(.post, url, ["a": "b/c"])
    let draft = request.draft(now: 1_700_000_000)
    func value(_ draft: EventDraft, _ name: String) -> String? {
      let tag = draft.tags.first { $0.name == name }
      return tag?.fields.last
    }
    #expect(draft.kind == 27_235 && draft.content.isEmpty && draft.createdAt == 1_700_000_000)
    #expect(value(draft, "u") == url.absoluteString && value(draft, "method") == "POST")
    #expect(request.body == Data(#"{"a":"b/c"}"#.utf8))
    #expect(value(draft, "payload") == PushHash.hex(Data(#"{"a":"b/c"}"#.utf8)))
    #expect(try #require(value(draft, "d")).utf8.count >= 22)
    #expect(value(draft, "d") != value(request.draft(now: 1_700_000_000), "d"))
    #expect(value(PushRequest(.get, url).draft(now: 1), "payload") == nil)

    let event = me.sign(createdAt: draft.createdAt, kind: draft.kind, tags: draft.tags, content: "")
    let header = try #require(request.signed(by: event).headers["Authorization"])
    let sent = try #require(Data(base64Encoded: String(header.dropFirst("Nostr ".count))))
    #expect(header.hasPrefix("Nostr "))
    #expect(try Event(json: Array(sent)) == event)
  }

  @Test func recordsComeBackAsTheyWereKept() throws {
    var phone = try PushPhone(try PushFixtures.server(), me)
    try phone.begin()
    phone.record.name = "Example"
    phone.record.take(.registration(phone.record.registrations[me.publicKey], TestSigner(label: "gone").publicKey))
    let isLeft = phone.record.keepOnly([me.publicKey])
    #expect(isLeft && phone.record.leaving.count == 1)
    let again = try #require(PushRecord(stored: phone.record.stored))
    #expect(again.server == phone.record.server && again.name == "Example")
    #expect(again.keys.json == phone.record.keys.json && again.handle == phone.record.handle)
    #expect(again.registrations == phone.record.registrations && again.isOn(for: me.publicKey))
    #expect(again.leaving.count == 1 && again.leaving == phone.record.leaving)
    #expect(PushRecord(stored: Data("{}".utf8)) == nil)
  }

  /// Nothing of it in a log, however it gets there.
  @Test func nothingSecretIsPrinted() throws {
    var phone = try PushPhone(try PushFixtures.server(), me)
    try phone.begin()
    let request = try #require(phone.sent.last)
    let registration = try #require(phone.record.registrations[me.publicKey])
    let handle = try #require(phone.record.handle)
    let things: [Any] = [
      phone.record, phone.record.keys, handle, registration, request, PushLeaving(id: "a", token: "b", until: 1),
      PushAnswer(status: 201, body: Data(#"{"token":"secret"}"#.utf8)),
    ]
    for thing in things {
      var dumped = ""
      dump(thing, to: &dumped)
      #expect(Mirror(reflecting: thing).children.isEmpty && dumped.contains("hidden"))
      #expect("\(thing)".hasSuffix("hidden)") && String(reflecting: thing).contains("hidden"))
    }
  }

  // MARK: The build

  @Test func aBuildWithoutPushHasNoServers() {
    func build(_ settings: [String: String], _ environment: PushEnvironment? = .sandbox) -> PushBuild? {
      PushBuild(environment: environment) { settings[$0] }
    }
    let push = ["AstrenzaPush": "YES", "AstrenzaPushBridge": "bridge.example.org"]
    #expect(build(push)?.bridge.name == "bridge.example.org" && build(push)?.suggested == nil)
    #expect(build(push, nil) == nil && build([:]) == nil)
    #expect(build(push.merging(["AstrenzaPush": "NO"]) { $1 }) == nil)
    #expect(build(push.merging(["AstrenzaPushBridge": ""]) { $1 }) == nil)
  }

  /// The signature says which of Apple's services knows the app, not the build configuration.
  @Test func theProfileNamesApplesService() {
    func environment(_ entitlement: String) -> PushEnvironment? {
      let list = """
        <?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict><key>Entitlements</key><dict>\
        \(entitlement)</dict></dict></plist>
        """
      return PushEnvironment(profile: Data([0x30, 0x82, 0xff]) + Data(list.utf8) + Data([0x00, 0xff]))
    }
    let key = "<key>aps-environment</key>"
    #expect(environment(key + "<string>development</string>") == .sandbox)
    #expect(environment(key + "<string>production</string>") == .production)
    #expect(environment("") == nil && PushEnvironment(profile: Data("nothing".utf8)) == nil)
  }
}
