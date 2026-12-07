import Testing

@testable import NostrKit

struct ClientMessageTests {
  static let event = Synthetic.event(tags: [["t", "x"]], content: "a\nb")

  @Test func encodesEveryType() throws {
    let filter = Filter(kinds: [1], limit: 2)
    let id = Synthetic.idA.hex
    let expectations: [(ClientMessage, String)] = [
      (
        .req(subscriptionID: "s1", filters: [filter, Filter(kinds: [0])]),
        "[\"REQ\",\"s1\",{\"kinds\":[1],\"limit\":2},{\"kinds\":[0]}]"
      ),
      (.close(subscriptionID: "s1"), "[\"CLOSE\",\"s1\"]"),
      (.event(Self.event), "[\"EVENT\",\(Self.event.rawJSONString)]"),
      (.auth(Self.event), "[\"AUTH\",\(Self.event.rawJSONString)]"),
      (.count(subscriptionID: "c", filters: [filter]), "[\"COUNT\",\"c\",{\"kinds\":[1],\"limit\":2}]"),
      (
        .negOpen(subscriptionID: "n", filter: filter, initialMessage: "6100"),
        "[\"NEG-OPEN\",\"n\",{\"kinds\":[1],\"limit\":2},\"6100\"]"
      ),
      (.negMsg(subscriptionID: "n", message: "61"), "[\"NEG-MSG\",\"n\",\"61\"]"),
      (.negClose(subscriptionID: "n"), "[\"NEG-CLOSE\",\"n\"]"),
    ]
    for (message, expected) in expectations {
      #expect(try message.encoded().utf8String == expected)
      #expect(try ClientMessage(json: message.encoded()) == message)
    }
    #expect(id.count == 64)
  }

  @Test func rawEventBytesAreSentUnchanged() throws {
    let raw =
      "{ \"sig\":\"\(Synthetic.sig.hex)\", \"id\":\"\(Synthetic.idA.hex)\",\"pubkey\":\"\(Synthetic.pubkeyA.hex)\","
      + "\"created_at\":1,\"kind\":1,\"tags\":[],\"content\":\"\\u00e9\",\"x\":1 }"
    let event = try Event(json: raw)
    #expect(try ClientMessage.event(event).encoded().utf8String == "[\"EVENT\",\(raw)]")
  }

  @Test func refusesInvalidMessages() throws {
    #expect(throws: NostrEncodingError.invalidSubscriptionID("")) {
      try ClientMessage.close(subscriptionID: "").encoded()
    }
    let long = String(repeating: "s", count: 65)
    #expect(throws: NostrEncodingError.invalidSubscriptionID(long)) {
      try ClientMessage.req(subscriptionID: long, filters: [Filter()]).encoded()
    }
    #expect(try ClientMessage.close(subscriptionID: String(repeating: "s", count: 64)).encoded().isEmpty == false)
    // The limit counts UTF-8 bytes, which is what a relay can measure: 16 four-byte emoji pass, 17 do not, and one
    // grapheme of many scalars is still many bytes.
    #expect(ClientMessage.isValidSubscriptionID(String(repeating: "\u{1F600}", count: 16)))
    #expect(!ClientMessage.isValidSubscriptionID(String(repeating: "\u{1F600}", count: 17)))
    #expect(
      !ClientMessage.isValidSubscriptionID(String(repeating: "\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467}", count: 4)))
    #expect(throws: NostrEncodingError.noFilters) { try ClientMessage.req(subscriptionID: "s", filters: []).encoded() }
    #expect(throws: NostrEncodingError.noFilters) {
      try ClientMessage.count(subscriptionID: "s", filters: []).encoded()
    }
    #expect(throws: NostrEncodingError.invalidHexPayload) {
      try ClientMessage.negMsg(subscriptionID: "n", message: "6").encoded()
    }
    #expect(throws: NostrEncodingError.invalidHexPayload) {
      try ClientMessage.negOpen(subscriptionID: "n", filter: Filter(), initialMessage: "AB").encoded()
    }
  }

  @Test func subscriptionIDsAreEscaped() throws {
    #expect(try ClientMessage.close(subscriptionID: "a\"\u{1}").encoded().utf8String == "[\"CLOSE\",\"a\\\"\\u0001\"]")
  }
}

struct RelayMessageTests {
  static func decode(_ text: String) throws -> RelayMessage {
    try RelayMessage(json: Array(text.utf8))
  }

  static let id = Synthetic.idA.hex

  @Test func ok() throws {
    #expect(
      try Self.decode("[\"OK\",\"\(Self.id)\",true,\"\"]")
        == .ok(eventID: Synthetic.idA, accepted: true, reason: RelayReason("")))
    guard
      case .ok(_, let accepted, let reason) = try Self.decode(
        "[\"OK\",\"\(Self.id)\",false,\"rate-limited: slow down there chief\",\"1000\"]")
    else {
      Issue.record("not OK")
      return
    }
    #expect(!accepted)
    #expect(reason.prefix == .rateLimited)
    #expect(reason.message == "slow down there chief")
    #expect(reason.retryAfterMilliseconds == 1000)
    // An old relay without the message element.
    #expect(
      try Self.decode("[\"OK\",\"\(Self.id)\",true]")
        == .ok(eventID: Synthetic.idA, accepted: true, reason: RelayReason("")))
    #expect(throws: NostrDecodingError.self) { try Self.decode("[\"OK\",\"abc\",true,\"\"]") }
    #expect(throws: NostrDecodingError.self) { try Self.decode("[\"OK\",\"\(Self.id)\",\"true\",\"\"]") }
  }

  @Test func eoseWithNIP67Hints() throws {
    #expect(try Self.decode("[\"EOSE\",\"s\"]") == .eose(subscriptionID: "s", hints: nil))
    #expect(try Self.decode("[\"EOSE\",\"s\",[]]") == .eose(subscriptionID: "s", hints: []))
    #expect(try Self.decode("[\"EOSE\",\"sub2\",[\"finish\"]]") == .eose(subscriptionID: "sub2", hints: [.finish]))
    #expect(try Self.decode("[\"EOSE\",\"sub2b\",[\"more\"]]") == .eose(subscriptionID: "sub2b", hints: [.more]))
    #expect(
      try Self.decode("[\"EOSE\",\"sub4\",[\"auth\",\"finish\",\"later\"]]")
        == .eose(subscriptionID: "sub4", hints: [.auth, .finish, .unknown("later")]))
    #expect(throws: NostrDecodingError.self) { try Self.decode("[\"EOSE\"]") }
  }

  /// NIP-67 hints are advisory, so a malformed hints element must not drop the EOSE itself.
  @Test func eoseToleratesMalformedHints() throws {
    #expect(try Self.decode("[\"EOSE\",\"s\",\"finish\"]") == .eose(subscriptionID: "s", hints: nil))
    #expect(try Self.decode("[\"EOSE\",\"s\",{\"a\":1}]") == .eose(subscriptionID: "s", hints: nil))
    #expect(try Self.decode("[\"EOSE\",\"s\",null]") == .eose(subscriptionID: "s", hints: nil))
    #expect(try Self.decode("[\"EOSE\",\"s\",[1]]") == .eose(subscriptionID: "s", hints: []))
    #expect(
      try Self.decode("[\"EOSE\",\"s\",[\"more\",null,[\"finish\"],\"finish\"]]")
        == .eose(subscriptionID: "s", hints: [.more, .finish]))
  }

  /// Params are advisory too: an unreadable one is dropped, the reason kept. CLOSED, like OK, survives a relay that
  /// leaves out the message.
  @Test func reasonsTolerateMalformedParamsAndMissingMessage() throws {
    #expect(
      try Self.decode("[\"CLOSED\",\"s\",\"x\",{}]") == .closed(subscriptionID: "s", reason: RelayReason("x")))
    #expect(
      try Self.decode("[\"CLOSED\",\"s\",\"x\",[\"1\"]]") == .closed(subscriptionID: "s", reason: RelayReason("x")))
    #expect(
      try Self.decode("[\"OK\",\"\(Self.id)\",false,\"blocked: x\",true]")
        == .ok(eventID: Synthetic.idA, accepted: false, reason: RelayReason("blocked: x")))
    #expect(
      try Self.decode("[\"NEG-ERR\",\"n\",\"closed: x\",{}]")
        == .negErr(subscriptionID: "n", reason: RelayReason("closed: x")))
    #expect(try Self.decode("[\"CLOSED\",\"s\"]") == .closed(subscriptionID: "s", reason: RelayReason("")))
    // A reason that is there but not a string is still malformed.
    #expect(throws: NostrDecodingError.self) { try Self.decode("[\"CLOSED\",\"s\",1]") }
    #expect(throws: NostrDecodingError.self) { try Self.decode("[\"OK\",\"\(Self.id)\",true,{}]") }
  }

  @Test(arguments: [
    (
      "auth-required: we can't serve DMs to unauthenticated users", RelayReason.Prefix.authRequired,
      "we can't serve DMs to unauthenticated users"
    ),
    ("rate-limited: slow down there chief", .rateLimited, "slow down there chief"),
    ("restricted: not allowed", .restricted, "not allowed"),
    ("blocked: you are banned", .blocked, "you are banned"),
    ("error: could not connect to the database", .error, "could not connect to the database"),
    ("unsupported: filter contains unknown elements", .unsupported, "filter contains unknown elements"),
    ("invalid:no space", .invalid, "no space"),
    ("duplicate: already have this event", .duplicate, "already have this event"),
    ("pow: difficulty 26 is less than 30", .pow, "difficulty 26 is less than 30"),
    ("mute: ignored", .mute, "ignored"),
    ("closed: you took too long to respond!", .closed, "you took too long to respond!"),
    ("payment-required: pay", .other("payment-required"), "pay"),
  ])
  func closedPrefixes(_ raw: String, _ prefix: RelayReason.Prefix, _ message: String) throws {
    guard case .closed(let subscriptionID, let reason) = try Self.decode("[\"CLOSED\",\"sub1\",\"\(raw)\"]") else {
      Issue.record("not CLOSED")
      return
    }
    #expect(subscriptionID == "sub1")
    #expect(reason.prefix == prefix)
    #expect(reason.message == message)
    #expect(reason.raw == raw)
  }

  @Test(arguments: ["", "no prefix here", "two words: x", ":empty prefix", "Error: capitalised", "shutting down"])
  func reasonsWithoutPrefix(_ raw: String) {
    let reason = RelayReason(raw)
    #expect(reason.prefix == nil)
    #expect(reason.message == raw)
  }

  @Test func rateLimitParams() {
    #expect(RelayReason("rate-limited: x", params: "2500").retryAfterMilliseconds == 2500)
    #expect(RelayReason("rate-limited: x").retryAfterMilliseconds == nil)
    for params in ["0", "0100", "-5", "1.5", "", "abc", "99999999999999999999999"] {
      #expect(RelayReason("rate-limited: x", params: params).retryAfterMilliseconds == nil, "\(params)")
    }
    #expect(RelayReason("error: x", params: "1000").retryAfterMilliseconds == nil)
  }

  /// The prefix colon and the space after it are found as scalars, so a message that starts with a combining mark
  /// keeps its prefix.
  @Test func reasonWithACombiningMarkAfterTheColon() {
    let tight = RelayReason("blocked:\u{301}x")
    #expect(tight.prefix == .blocked)
    #expect(tight.message == "\u{301}x")
    let spaced = RelayReason("blocked: \u{3099}x")
    #expect(spaced.prefix == .blocked)
    #expect(spaced.message == "\u{3099}x")
  }

  @Test func closedWithParams() throws {
    guard
      case .closed(_, let reason) = try Self.decode(
        "[\"CLOSED\",\"sub1...\",\"rate-limited: slow down there chief\",\"2500\"]")
    else {
      Issue.record("not CLOSED")
      return
    }
    #expect(reason.retryAfterMilliseconds == 2500)
  }

  @Test func otherTypes() throws {
    #expect(try Self.decode("[\"NOTICE\",\"hello\"]") == .notice("hello"))
    #expect(try Self.decode("[\"AUTH\",\"challengestringhere\"]") == .auth(challenge: "challengestringhere"))
    #expect(
      try Self.decode("[\"COUNT\",\"q\",{\"count\":42}]") == .count(subscriptionID: "q", result: CountResult(count: 42))
    )
    #expect(
      try Self.decode("[\"COUNT\",\"q\",{\"count\":7,\"approximate\":true,\"hll\":\"00ff\",\"x\":1}]")
        == .count(subscriptionID: "q", result: CountResult(count: 7, isApproximate: true, hll: "00ff")))
    #expect(try Self.decode("[\"NEG-MSG\",\"n\",\"61\"]") == .negMsg(subscriptionID: "n", message: "61"))
    guard case .negErr(_, let reason) = try Self.decode("[\"NEG-ERR\",\"n\",\"blocked: this query is too big\",500000]")
    else {
      Issue.record("not NEG-ERR")
      return
    }
    #expect(reason.prefix == .blocked)
    #expect(reason.params == "500000")
  }

  @Test(arguments: [
    "[\"COUNT\",\"q\",{}]", "[\"COUNT\",\"q\",{\"count\":-1}]", "[\"COUNT\",\"q\",{\"count\":1.5}]",
    "[\"COUNT\",\"q\"]",
    "[\"NEG-MSG\",\"n\",\"6\"]", "[\"NEG-MSG\",\"n\",\"zz\"]", "[\"NOTICE\"]", "[\"NOTICE\",1]", "[\"AUTH\",{}]",
    "[\"EVENT\",\"s\"]", "[\"EVENT\",\"s\",{}]", "[\"EVENT\",1,{}]", "[\"CLOSED\"]",
    "[\"NEG-ERR\",\"n\"]",
  ])
  func rejectsMalformed(_ text: String) {
    #expect(throws: NostrDecodingError.self) { try Self.decode(text) }
  }

  @Test func unknownAndNonMessages() {
    #expect(throws: NostrDecodingError.unknownMessageType("HELLO")) { try Self.decode("[\"HELLO\",1]") }
    #expect(throws: NostrDecodingError.unknownMessageType("event")) { try Self.decode("[\"event\",\"s\",{}]") }
    for text in ["[]", "{}", "\"EVENT\"", "[1,2]", "null", "[null]"] {
      #expect(throws: NostrDecodingError.notAMessage, "\(text)") { try Self.decode(text) }
    }
  }

  @Test func trailingElementsAreTolerated() throws {
    #expect(try Self.decode("[\"NOTICE\",\"x\",\"y\",{}]") == .notice("x"))
    #expect(try Self.decode("[\"AUTH\",\"c\",1]") == .auth(challenge: "c"))
  }

  @Test func encodesAndRoundTrips() throws {
    let event = Synthetic.event()
    let messages: [RelayMessage] = [
      .event(subscriptionID: "s", event: event),
      .ok(eventID: Synthetic.idA, accepted: false, reason: RelayReason("rate-limited: x", params: "10")),
      .eose(subscriptionID: "s", hints: nil),
      .eose(subscriptionID: "s", hints: [.more, .unknown("z")]),
      .closed(subscriptionID: "s", reason: RelayReason("auth-required: login")),
      .notice("n\"o"),
      .auth(challenge: "c"),
      .count(subscriptionID: "q", result: CountResult(count: 3, isApproximate: true, hll: "ab")),
      .negMsg(subscriptionID: "n", message: "61"),
      .negErr(subscriptionID: "n", reason: RelayReason("closed: timeout")),
    ]
    for message in messages {
      #expect(try RelayMessage(json: message.encoded()) == message)
    }
    #expect(
      RelayMessage.eose(subscriptionID: "s", hints: [.finish]).encoded().utf8String == "[\"EOSE\",\"s\",[\"finish\"]]")
  }
}
