import Testing

@testable import NostrKit

struct NoteHintsTests {
  @Test func relaysAreKeptOnceByBytesUpToTheLimit() {
    let precomposed = "wss://" + "caf\u{E9}.example.com"
    let decomposed = "wss://" + "cafe\u{301}.example.com"
    let hints = NoteHints(
      explicit: ["wss://a.example.com", "", "wss://a.example.com", precomposed, decomposed, "wss://b.example.com"])
    // Canonically equivalent spellings are two relays: relays compare bytes.
    #expect(hints.explicit == ["wss://a.example.com", precomposed, decomposed])
    #expect(hints.explicit.count == NoteHints.relayLimit)
  }

  @Test func mergingKeepsTheFirstRelaysAndAuthorAndEveryReferencingEvent() {
    let first = NoteHints(
      explicit: ["wss://a.example.com"], author: Synthetic.pubkeyA, referencing: [Synthetic.idA])
    let second = NoteHints(
      explicit: ["wss://b.example.com", "wss://a.example.com"], author: Synthetic.pubkeyB,
      referencing: [Synthetic.idB, Synthetic.idA])
    let merged = first.merged(with: second)
    #expect(merged.explicit == ["wss://a.example.com", "wss://b.example.com"])
    #expect(merged.author == Synthetic.pubkeyA)
    #expect(merged.referencing == [Synthetic.idA, Synthetic.idB])
    #expect(NoteHints().merged(with: second).author == Synthetic.pubkeyB)
  }
}
