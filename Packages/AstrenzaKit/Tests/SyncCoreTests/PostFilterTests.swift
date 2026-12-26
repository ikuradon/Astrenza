import NostrKit
import NostrTestSupport
import RelayCore
import Testing

@testable import SyncCore

/// A filter of the user's own as text (docs/spec.md, "Timelines"): what a timeline can show is taken, and what it cannot
/// is said, never left out without a word.
struct PostFilterTests {
  typealias Fix = SyncFixtures

  @Test(
    arguments: [
      (##"{"kinds":[1],"#t":["cats"]}"##, .init(filter: Filter(kinds: [1], tagValues: ["t": ["cats"]]), leftOut: [])),
      (
        ##" [{"#p":["a"],"limit":20,"since":5}] "##,
        .init(filter: Filter(kinds: [1, 6], tagValues: ["p": ["a"]]), leftOut: [.range])
      ),
      (
        ##"{"kinds":[30023,6,7],"#r":["b"]}"##,
        .init(filter: Filter(kinds: [6], tagValues: ["r": ["b"]]), leftOut: [.kinds])
      ),
    ] as [(String, PostFilter.Reading)])
  func aFilterIsRead(text: String, reading: PostFilter.Reading) throws {
    #expect(try PostFilter.read(text) == reading)
  }

  @Test(
    arguments: [
      ("", .unreadable), ("cats", .unreadable), ("[]", .unreadable), (##"["REQ","a",{"kinds":[1]}]"##, .unreadable),
      (##"[{"kinds":[1]},{"kinds":[6]}]"##, .several), (##"{"kinds":[7]}"##, .noPosts),
      (##"{"ids":[]}"##, .notForTimelines(field: "ids")), (##"{"search":"cats"}"##, .notForTimelines(field: "search")),
      (##"{"authors":["npub1"]}"##, .invalid(field: "authors")), (##"{"#t":[]}"##, .invalid(field: "#t")),
      (##"{"tags":["cats"]}"##, .unknown(field: "tags")),
      ("{\"#t\":[" + (0...500).map { "\"\($0)\"" }.joined(separator: ",") + "]}", .tooLong),
    ] as [(String, PostFilter.Problem)])
  func whatIsNoFilterForATimelineSaysWhy(text: String, problem: PostFilter.Problem) {
    #expect(throws: problem) { try PostFilter.read(text) }
  }

  /// One that asks for nothing would show whatever is on this device, and an index relay has no posts.
  @Test func aFilterNamesSomething() {
    #expect(PostFilter() == nil)
    #expect(PostFilter(relays: [BootstrapRelays.indexes[0]]) == nil)
    #expect(PostFilter(relays: [Fix.relayA]) != nil)
    #expect(PostFilter(posts: Filter(kinds: [1], tagValues: ["t": ["cats"]])) != nil)
  }

  /// A list names people without being for them: nobody's relays are looked for to tell them.
  @Test(arguments: [30_000, 39_089]) func nobodyOnAListIsToldOfIt(kind: Int) {
    let list = Fix.authors[0].sign(
      createdAt: 1, kind: kind, tags: [["d", "a"], ["p", Fix.authors[1].publicKey.hex]], content: "")
    #expect(PublishPlanner.people(of: list).isEmpty)
  }
}
