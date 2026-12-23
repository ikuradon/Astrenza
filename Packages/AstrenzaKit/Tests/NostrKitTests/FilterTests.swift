import Testing

@testable import NostrKit

struct FilterTests {
  static let event = Synthetic.event(
    id: Synthetic.idA, pubkey: Synthetic.pubkeyA, createdAt: 1000, kind: 1,
    tags: [["e", Synthetic.idB.hex], ["p", Synthetic.pubkeyB.hex], ["t", "nostr", "extra"], ["t"], ["T", "\u{E9}"]])

  struct Case: CustomTestStringConvertible, Sendable {
    let name: String
    let filter: Filter
    let matches: Bool
    var testDescription: String { name }
  }

  static let cases: [Case] = [
    Case(name: "empty filter", filter: Filter(), matches: true),
    Case(name: "id", filter: Filter(ids: [Synthetic.idC, Synthetic.idA]), matches: true),
    Case(name: "other id", filter: Filter(ids: [Synthetic.idC]), matches: false),
    Case(name: "empty ids", filter: Filter(ids: []), matches: false),
    Case(name: "author", filter: Filter(authors: [Synthetic.pubkeyA]), matches: true),
    Case(name: "other author", filter: Filter(authors: [Synthetic.pubkeyB]), matches: false),
    Case(name: "empty authors", filter: Filter(authors: []), matches: false),
    Case(name: "kind", filter: Filter(kinds: [6, 1]), matches: true),
    Case(name: "other kind", filter: Filter(kinds: [0]), matches: false),
    Case(name: "empty kinds", filter: Filter(kinds: []), matches: false),
    Case(name: "since equal", filter: Filter(since: 1000), matches: true),
    Case(name: "since after", filter: Filter(since: 1001), matches: false),
    Case(name: "until equal", filter: Filter(until: 1000), matches: true),
    Case(name: "until before", filter: Filter(until: 999), matches: false),
    Case(name: "since and until", filter: Filter(since: 1000, until: 1000), matches: true),
    Case(name: "#e", filter: Filter(tagValues: ["e": [Synthetic.idB.hex]]), matches: true),
    Case(name: "#e other", filter: Filter(tagValues: ["e": [Synthetic.idC.hex]]), matches: false),
    Case(name: "#p and #t", filter: Filter(tagValues: ["p": [Synthetic.pubkeyB.hex], "t": ["nostr"]]), matches: true),
    Case(
      name: "#p and wrong #t", filter: Filter(tagValues: ["p": [Synthetic.pubkeyB.hex], "t": ["x"]]), matches: false),
    Case(name: "only the first value is indexed", filter: Filter(tagValues: ["t": ["extra"]]), matches: false),
    Case(name: "tag names are case sensitive", filter: Filter(tagValues: ["T": ["nostr"]]), matches: false),
    Case(name: "tag values compare by bytes", filter: Filter(tagValues: ["T": ["e\u{301}"]]), matches: false),
    Case(name: "tag value bytes equal", filter: Filter(tagValues: ["T": ["\u{E9}"]]), matches: true),
    Case(name: "empty tag list", filter: Filter(tagValues: ["t": []]), matches: false),
    Case(name: "absent tag", filter: Filter(tagValues: ["a": ["x"]]), matches: false),
    Case(name: "limit is not applied", filter: Filter(limit: 0), matches: true),
    Case(
      name: "all conditions",
      filter: Filter(
        ids: [Synthetic.idA], authors: [Synthetic.pubkeyA], kinds: [1], tagValues: ["e": [Synthetic.idB.hex]],
        since: 1, until: 2000, limit: 1),
      matches: true),
    Case(
      name: "one condition fails",
      filter: Filter(ids: [Synthetic.idA], authors: [Synthetic.pubkeyA], kinds: [7]), matches: false),
  ]

  @Test(arguments: cases)
  func matching(_ testCase: Case) {
    #expect(testCase.filter.matches(Self.event) == testCase.matches)
  }

  @Test func encodesWithStableKeyOrder() throws {
    let filter = Filter(
      ids: [Synthetic.idA], authors: [Synthetic.pubkeyA], kinds: [1, 6], tagValues: ["p": ["x"], "e": ["y\""]],
      since: 10, until: 20, limit: 5)
    #expect(
      try filter.jsonBytes().utf8String
        == "{\"ids\":[\"\(Synthetic.idA.hex)\"],\"authors\":[\"\(Synthetic.pubkeyA.hex)\"],\"kinds\":[1,6],"
        + "\"#e\":[\"y\\\"\"],\"#p\":[\"x\"],\"since\":10,\"until\":20,\"limit\":5}")
    #expect(try Filter().jsonBytes().utf8String == "{}")
  }

  /// NIP-50: a stored event never matches a search by its other fields, though a relay may answer it with one that has
  /// them.
  @Test func aSearchIsForTheRelayToMatch() throws {
    let filter = Filter(kinds: [1], until: 2000, limit: 5, search: "two \"words\"")
    #expect(
      try filter.jsonBytes().utf8String
        == #"{"kinds":[1],"until":2000,"limit":5,"search":"two \"words\""}"#)
    #expect(try Filter(json: filter.jsonBytes()) == filter)
    #expect(!filter.matches(Self.event))
    #expect(filter.admits(Self.event))
    #expect(!Filter(kinds: [0], search: "words").admits(Self.event))
  }

  @Test func roundTrips() throws {
    let filter = Filter(
      authors: [Synthetic.pubkeyA, Synthetic.pubkeyB], kinds: [0], tagValues: ["t": ["日本"]], since: 0, limit: 0)
    #expect(try Filter(json: filter.jsonBytes()) == filter)
  }

  @Test(arguments: ["ee", "", "1", "#"])
  func rejectsInvalidTagKeysOnEncode(_ key: String) {
    #expect(throws: NostrEncodingError.invalidTagFilterKey(key)) { try Filter(tagValues: [key: ["x"]]).jsonBytes() }
  }

  @Test(arguments: [
    "{\"search\":1}", "{\"#ee\":[\"x\"]}", "{\"ids\":[\"ABC\"]}", "{\"kinds\":[1.5]}", "{\"kinds\":[70000]}",
    "{\"limit\":-1}", "{\"since\":\"1\"}", "{\"#e\":[1]}", "[]", "{\"authors\":\"x\"}",
  ])
  func rejectsInvalidFilters(_ text: String) {
    #expect(throws: NostrDecodingError.self) { try Filter(json: Array(text.utf8)) }
  }
}
