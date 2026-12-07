import Foundation
import Testing

@testable import NostrKit

struct EventTests {
  static let pubkey = String(repeating: "a1", count: 32)
  static let id = String(repeating: "0a", count: 32)
  static let sig = String(repeating: "5e", count: 64)

  static func json(
    id: String = id, pubkey: String = pubkey, createdAt: String = "1700000000", kind: String = "1",
    tags: String = "[]", content: String = "\"hi\"", sig: String = sig, extra: String = ""
  ) -> String {
    "{\"id\":\"\(id)\",\"pubkey\":\"\(pubkey)\",\"created_at\":\(createdAt),\"kind\":\(kind),"
      + "\"tags\":\(tags),\"content\":\(content),\"sig\":\"\(sig)\"\(extra)}"
  }

  @Test func decodesFieldsAndKeepsRawBytes() throws {
    let text =
      " { \"kind\" : 1 , \"content\":\"a\\u00e9\\n\", \"tags\":[[\"e\",\"x\"],[\"t\"]],"
      + "\"created_at\":1700000000,\"pubkey\":\"\(Self.pubkey)\",\"id\":\"\(Self.id)\",\"sig\":\"\(Self.sig)\","
      + "\"extra\":{\"nested\":[1,2.5,null,true]}} "
    let event = try Event(json: text)
    #expect(event.id.hex == Self.id)
    #expect(event.pubkey.hex == Self.pubkey)
    #expect(event.createdAt == 1_700_000_000)
    #expect(event.kind == 1)
    #expect(event.tags == [["e", "x"], ["t"]])
    #expect(event.content == "a\u{e9}\n")
    // The raw bytes are the object exactly as received: key order, spacing, escapes and unknown fields kept.
    #expect(event.rawJSONString == text.trimmingCharacters(in: .whitespaces))
  }

  @Test func rawJSONIsTheObjectInsideARelayMessage() throws {
    let object = Self.json(content: "\"x\\/y\"", extra: ",\"seen_on\":[]")
    let message = "[\"EVENT\", \"sub\",  \(object)  ]"
    guard case .event(let subscriptionID, let event) = try RelayMessage(json: Array(message.utf8)) else {
      Issue.record("not an event")
      return
    }
    #expect(subscriptionID == "sub")
    #expect(event.rawJSONString == object)
    #expect(event.content == "x/y")
  }

  @Test(arguments: [
    ("id", json(id: String(repeating: "0A", count: 32))),
    ("short id", json(id: String(repeating: "0a", count: 31))),
    ("pubkey", json(pubkey: "npub1xyz")),
    ("sig", json(sig: String(repeating: "5e", count: 63))),
    ("kind negative", json(kind: "-1")),
    ("kind too large", json(kind: "65536")),
    ("kind fraction", json(kind: "1.0")),
    ("kind string", json(kind: "\"1\"")),
    ("created_at exponent", json(createdAt: "1.7e9")),
    ("created_at overflow", json(createdAt: "99999999999999999999")),
    ("tags object", json(tags: "{}")),
    ("tag not array", json(tags: "[\"e\"]")),
    ("tag number", json(tags: "[[\"e\",1]]")),
    ("tag null", json(tags: "[[\"e\",null]]")),
    ("content number", json(content: "1")),
    ("duplicate key", json(extra: ",\"kind\":1")),
  ])
  func rejectsInvalidFields(_ label: String, _ text: String) {
    #expect(throws: NostrDecodingError.self, "\(label)") { try Event(json: text) }
  }

  @Test(arguments: ["id", "pubkey", "created_at", "kind", "tags", "content", "sig"])
  func rejectsMissingField(_ field: String) throws {
    let node = try JSONParser.parse(Array(Self.json().utf8))
    let members = node.objectValue?.filter { $0.key != field } ?? []
    var text = "{"
    for (offset, member) in members.enumerated() {
      if offset > 0 { text += "," }
      let source = Array(Self.json().utf8)
      text += "\"\(member.key)\":" + Array(source[member.value.range]).utf8String
    }
    text += "}"
    #expect(throws: NostrDecodingError.missingField(field)) { try Event(json: text) }
  }

  @Test func acceptsEmptyTagsAndKindBounds() throws {
    #expect(try Event(json: Self.json(kind: "0", tags: "[[]]")).tags == [NostrKit.Tag([])])
    #expect(try Event(json: Self.json(kind: "65535")).kind == 65_535)
  }

  @Test func builtEventRoundTrips() throws {
    let event = Synthetic.event(tags: [["e", Synthetic.idB.hex, "", "root"], ["t", "a\"b"]], content: "line\n\u{1}")
    let decoded = try Event(json: event.rawJSON)
    #expect(decoded == event)
  }

  @Test func kindClasses() {
    #expect(Event.kindClass(of: 1) == .regular)
    #expect(Event.kindClass(of: 0) == .replaceable)
    #expect(Event.kindClass(of: 3) == .replaceable)
    #expect(Event.kindClass(of: 10_002) == .replaceable)
    #expect(Event.kindClass(of: 22_242) == .ephemeral)
    #expect(Event.kindClass(of: 30_023) == .addressable)
    #expect(Event.kindClass(of: 44) == .regular)
    #expect(Event.kindClass(of: 45) == .unclassified)
  }
}

struct CanonicalSerializationTests {
  static func serialize(content: String, tags: [NostrKit.Tag] = []) -> String {
    Event.canonicalSerialization(
      pubkey: Synthetic.pubkeyA, createdAt: 1_700_000_000, kind: 1, tags: tags, content: content
    ).utf8String
  }

  static let prefix = "[0,\"\(Synthetic.pubkeyA.hex)\",1700000000,1,"

  @Test func layoutHasNoWhitespace() {
    #expect(
      Self.serialize(content: "hi", tags: [["e", "x", ""], []]) == Self.prefix + "[[\"e\",\"x\",\"\"],[]],\"hi\"]")
  }

  /// NIP-01 lists exactly seven escapes; all other characters are written verbatim.
  @Test(arguments: [
    ("\n", "\\n"), ("\"", "\\\""), ("\\", "\\\\"), ("\r", "\\r"), ("\t", "\\t"), ("\u{8}", "\\b"), ("\u{C}", "\\f"),
    // Not escaped by NIP-01 (a generic JSON encoder would write \u0000, \u0001, \u001f or \/):
    ("\u{0}", "\u{0}"), ("\u{1}", "\u{1}"), ("\u{1F}", "\u{1F}"), ("\u{7F}", "\u{7F}"), ("/", "/"),
    // Unicode is written as UTF-8, never as \u escapes:
    ("\u{2028}", "\u{2028}"), ("\u{2029}", "\u{2029}"), ("\u{A0}", "\u{A0}"), ("\u{FEFF}", "\u{FEFF}"),
    ("日本語", "日本語"), ("👩‍👩‍👧", "👩‍👩‍👧"), ("e\u{301}", "e\u{301}"), ("</script>", "</script>"),
  ])
  func escapes(_ input: String, _ expected: String) {
    #expect(Self.serialize(content: input) == Self.prefix + "[],\"\(expected)\"]")
    #expect(Self.serialize(content: "", tags: [[input]]) == Self.prefix + "[[\"\(expected)\"]],\"\"]")
  }

  /// Swift treats "é" and "e + combining acute" as equal strings; the serialization must keep the scalars received.
  @Test func keepsScalarsOfCanonicallyEquivalentStrings() {
    let composed = Self.serialize(content: "\u{E9}")
    let decomposed = Self.serialize(content: "e\u{301}")
    #expect(Array(composed.utf8) != Array(decomposed.utf8))
  }

  @Test func decodedEscapesSerializeAsNIP01() throws {
    let event = try Event(json: EventTests.json(content: "\"\\u0001\\u001f\\b\\f\\n\\r\\t\\\"\\\\\\/\\ud83d\\ude00\""))
    #expect(event.content == "\u{1}\u{1F}\u{8}\u{C}\n\r\t\"\\/😀")
    #expect(
      event.canonicalSerialization.utf8String
        == "[0,\"\(EventTests.pubkey)\",1700000000,1,[],\"\u{1}\u{1F}\\b\\f\\n\\r\\t\\\"\\\\/😀\"]")
  }
}
