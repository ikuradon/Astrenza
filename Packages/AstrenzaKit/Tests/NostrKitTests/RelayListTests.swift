import Testing

@testable import NostrKit

/// NIP-65 relay lists, the NIP-02 legacy relay map and follows, on synthetic events (R12).
struct RelayListTests {
  @Test func relayListMarkers() {
    let event = Synthetic.event(
      kind: 10_002,
      tags: [
        ["r", "wss://both.example"], ["r", "wss://read.example", "read"], ["r", "wss://write.example", "write"],
        ["r", "wss://odd.example", "sometimes"], ["r"], ["p", "wss://not-r.example"],
      ])
    #expect(
      RelayLists.entries(relayList: event) == [
        RelayListEntry(url: "wss://both.example", read: true, write: true),
        RelayListEntry(url: "wss://read.example", read: true, write: false),
        RelayListEntry(url: "wss://write.example", read: false, write: true),
      ])
    #expect(RelayLists.entries(relayList: Synthetic.event(kind: 3, tags: [["r", "wss://x.example"]])).isEmpty)
  }

  @Test func legacyRelayMap() {
    let content = """
      {"wss://a.example":{"read":true,"write":true},"wss://b.example":{"read":true,"write":false},\
      "wss://c.example":{},"wss://d.example":{"write":false},"wss://e.example":"rw",\
      "wss://f.example":{"write":"yes"},"wss://g.example":{"read":false,"extra":1}}
      """
    let entries = RelayLists.legacyEntries(contactList: Synthetic.event(kind: 3, content: content))
    #expect(
      entries == [
        RelayListEntry(url: "wss://a.example", read: true, write: true),
        RelayListEntry(url: "wss://b.example", read: true, write: false),
        RelayListEntry(url: "wss://c.example", read: true, write: true),
        RelayListEntry(url: "wss://d.example", read: true, write: false),
        RelayListEntry(url: "wss://g.example", read: false, write: true),
      ])
  }

  @Test(arguments: ["", "not json", "[]", "\"text\"", "{\"wss://a.example\":{}", "{\"k\":{},\"k\":{}}", "{} {}"])
  func malformedLegacyContentIsIgnored(_ content: String) {
    #expect(RelayLists.legacyEntries(contactList: Synthetic.event(kind: 3, content: content)) == nil)
  }

  @Test func follows() {
    let keyA = Synthetic.pubkeyA.hex
    let keyB = Synthetic.pubkeyB.hex
    let event = Synthetic.event(
      kind: 3,
      tags: [["p", keyA], ["p", keyB, "wss://hint.example"], ["p", keyA], ["p", "zz"], ["e", keyB], ["p"]])
    #expect(RelayLists.follows(contactList: event) == [Synthetic.pubkeyA, Synthetic.pubkeyB])
    #expect(RelayLists.follows(contactList: Synthetic.event(kind: 1, tags: [["p", keyA]])).isEmpty)
  }
}
