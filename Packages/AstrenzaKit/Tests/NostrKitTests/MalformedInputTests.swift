import Testing

@testable import NostrKit

/// Malformed bytes from the wire must end in a decoding error, never a trap. Every case here only has to return.
struct MalformedInputTests {
  static let validMessages: [String] = {
    let event = Synthetic.event(
      tags: [["e", Synthetic.idB.hex, "wss://relay.example.com", "root"], ["t", "日本"]], content: "x\n\"y\"😀")
    return [
      "[\"EVENT\",\"sub\",\(event.rawJSONString)]",
      "[\"OK\",\"\(Synthetic.idA.hex)\",false,\"rate-limited: x\",\"1000\"]",
      "[\"EOSE\",\"sub\",[\"finish\",\"auth\"]]",
      "[\"CLOSED\",\"sub\",\"auth-required: x\"]",
      "[\"COUNT\",\"q\",{\"count\":1,\"approximate\":true}]",
      "[\"NEG-ERR\",\"n\",\"blocked: x\",100]",
      "[\"REQ\",\"s\",{\"kinds\":[1],\"#e\":[\"\(Synthetic.idA.hex)\"],\"since\":1,\"limit\":10}]",
    ]
  }()

  /// Decodes with every entry point; the result does not matter.
  static func decodeEverywhere(_ bytes: [UInt8]) {
    _ = try? RelayMessage(json: bytes)
    _ = try? ClientMessage(json: bytes)
    _ = try? Event(json: bytes)
    _ = try? Filter(json: bytes)
  }

  @Test func everyTruncationFails() {
    for message in Self.validMessages {
      let bytes = Array(message.utf8)
      for length in 0..<bytes.count {
        let prefix = Array(bytes[0..<length])
        #expect(throws: NostrDecodingError.self) { try RelayMessage(json: prefix) }
        #expect(throws: NostrDecodingError.self) { try ClientMessage(json: prefix) }
      }
    }
  }

  @Test func seededByteFlipsNeverTrap() {
    var generator = SplitMix64(seed: 0x4E4F_5354_5231)
    for message in Self.validMessages {
      let original = Array(message.utf8)
      for _ in 0..<400 {
        var bytes = original
        let flips = Int.random(in: 1...4, using: &generator)
        for _ in 0..<flips {
          let index = Int.random(in: 0..<bytes.count, using: &generator)
          bytes[index] = UInt8.random(in: 0...255, using: &generator)
        }
        Self.decodeEverywhere(bytes)
      }
    }
  }

  @Test func seededRandomBytesNeverTrap() {
    var generator = SplitMix64(seed: 0x5241_4E44)
    let alphabet = Array("[]{}\",:\\0123456789-.eEtrufalsn u".utf8)
    for round in 0..<2000 {
      let length = Int.random(in: 0...200, using: &generator)
      let bytes: [UInt8] = (0..<length).map { _ in
        // Half the rounds draw from JSON punctuation so the parser gets deep into malformed structure.
        round.isMultiple(of: 2)
          ? alphabet[Int.random(in: 0..<alphabet.count, using: &generator)]
          : UInt8.random(in: 0...255, using: &generator)
      }
      Self.decodeEverywhere(bytes)
    }
  }

  @Test func deepNestingIsRefused() {
    let deep = String(repeating: "[", count: 100_000) + String(repeating: "]", count: 100_000)
    #expect(throws: NostrDecodingError.nestingTooDeep) { try RelayMessage(json: Array(deep.utf8)) }
    let objects = String(repeating: "{\"a\":", count: 10_000) + "1" + String(repeating: "}", count: 10_000)
    #expect(throws: NostrDecodingError.nestingTooDeep) { try Event(json: Array(objects.utf8)) }
    let allowed =
      String(repeating: "[", count: JSONParser.maxDepth) + String(repeating: "]", count: JSONParser.maxDepth)
    #expect(throws: NostrDecodingError.notAMessage) { try RelayMessage(json: Array(allowed.utf8)) }
  }

  @Test(arguments: [
    "[\"NOTICE\",\"\u{1}\"]",  // unescaped control character
    "[\"NOTICE\",\"\\ud800\"]",  // lone high surrogate
    "[\"NOTICE\",\"\\udc00\"]",  // lone low surrogate
    "[\"NOTICE\",\"\\ud800\\u0041\"]",  // high surrogate followed by a non-surrogate
    "[\"NOTICE\",\"\\x\"]",  // invalid escape
    "[\"NOTICE\",\"\\u12\"]",  // short unicode escape
    "[\"NOTICE\",\"x\"] x",  // trailing data
    "[\"NOTICE\",\"x\",]",  // trailing comma
    "[\"NOTICE\" \"x\"]",  // missing comma
    "[\"NOTICE\",01]",  // leading zero
    "[\"NOTICE\",1.]",  // bare decimal point
    "[\"NOTICE\",-]",  // bare minus
    "[\"NOTICE\",tru]",  // truncated literal
    "[\"NOTICE\",'x']",  // single quotes
    "\u{FEFF}[\"NOTICE\",\"x\"]",  // byte order mark
  ])
  func rejectsInvalidJSON(_ text: String) {
    #expect(throws: NostrDecodingError.self) { try RelayMessage(json: Array(text.utf8)) }
  }

  @Test func rejectsInvalidUTF8() {
    let bytes: [UInt8] = Array("[\"NOTICE\",\"".utf8) + [0xC3, 0x28] + Array("\"]".utf8)
    #expect(throws: NostrDecodingError.self) { try RelayMessage(json: bytes) }
    let overlong: [UInt8] = Array("[\"NOTICE\",\"".utf8) + [0xC0, 0xAF] + Array("\"]".utf8)
    #expect(throws: NostrDecodingError.self) { try RelayMessage(json: overlong) }
  }

  @Test func acceptsValidEscapesAndWhitespace() throws {
    #expect(
      try RelayMessage(json: Array(" \n\t[ \"NOTICE\" ,\r\"\\u00E9\\uD83D\\uDE00\" ] ".utf8)) == .notice("\u{E9}😀"))
  }
}
