import NostrKit
import RelayCore
import SyncCore
import Testing

@testable import Compose

/// What is suggested for the account's relay list (docs/spec.md, "Profile and relays"), and what each button makes of it.
struct RelayAdviceTests {
  static func url(_ name: String) -> RelayURL { RelayURL("wss://\(name).example.com") }

  static func entry(_ name: String, read: Bool = true, write: Bool = true) -> RelayListEntry {
    RelayListEntry(url: url(name).string, read: read, write: write)
  }

  static func lines(_ list: [RelayListEntry], _ change: (inout RelayRecord) -> Void) -> [RelayAdvice] {
    var record = RelayRecord()
    change(&record)
    return RelayAdvice.lines(for: list, knowing: record)
  }

  @Test func aRelayThatIsGoneIsRemovedAndOneThatRefusesIsReadOnly() {
    let list = [Self.entry("a"), Self.entry("b"), Self.entry("c", read: false), Self.entry("d")]
    let lines = Self.lines(list) {
      $0.silent = [Self.url("a"): 9, Self.url("d"): 6]
      $0.refusals = [
        Self.url("b"): .init(posts: 3, words: "blocked: no"), Self.url("c"): .init(posts: 8, words: ""),
        Self.url("d"): .init(posts: 2, words: "blocked: no"),
      ]
    }
    #expect(
      lines.map(\.reason) == [
        .silent(Self.url("a"), days: 9), .refuses(Self.url("c"), posts: 8, words: ""),
        .refuses(Self.url("b"), posts: 3, words: "blocked: no"),
      ])
    #expect(lines[0].changed == Array(list.dropFirst()))
    #expect(lines[1].changed == [list[0], list[1], list[3]], "without a use it leaves the list")
    #expect(lines[2].changed == [list[0], Self.entry("b", write: false), list[2], list[3]])
  }

  /// The offered one is where most of the followed write, and never one that is not known to take anybody.
  @Test func aSecondRelayIsOfferedForOneAlone() {
    let list = [Self.entry("a", read: false), Self.entry("b"), Self.entry("c", read: false)]
    let writers = [["paid"], ["paid", "c"], ["paid", "c"], ["d"]].map { $0.map(Self.url) }
    let reading = Self.lines(list) { ($0.writers, $0.offered) = (writers, [Self.url("c"), Self.url("d")]) }
    #expect(reading.map(\.reason) == [.alone(.reading, offered: Self.url("c"), people: 2)])
    #expect(reading.first?.changed == [list[0], list[1], Self.entry("c")], "it stays one entry")

    let both = Self.lines([Self.entry("b")]) { ($0.writers, $0.offered) = (writers, [Self.url("d")]) }
    #expect(both.map(\.reason) == [.alone(.both, offered: Self.url("d"), people: 1)])
    #expect(both.first?.changed == [Self.entry("b"), Self.entry("d")])
    #expect(Self.lines([Self.entry("b")]) { $0.writers = writers }.isEmpty, "nobody to offer")
    #expect(Self.lines(list + [Self.entry("e")]) { ($0.writers, $0.offered) = (writers, [Self.url("d")]) }.isEmpty)
  }

  /// The only relay to write to does not answer, or refuses: without it the list could not be saved, so a second one comes
  /// first.
  @Test(arguments: [true, false])
  func theOnlyRelayGoesOnceThereIsASecondOne(isSilent: Bool) {
    let list = [Self.entry("a", read: false), Self.entry("b", write: false), Self.entry("c", write: false)]
    let record: (inout RelayRecord) -> Void = {
      if isSilent { $0.silent = [Self.url("a"): 9] } else { $0.refusals = [Self.url("a"): .init(posts: 4, words: "")] }
      ($0.writers, $0.offered) = ([[Self.url("x")]], [Self.url("x")])
    }
    let first = Self.lines(list, record)
    #expect(first.map(\.reason) == [.alone(.writing, offered: Self.url("x"), people: 1)])
    let second = Self.lines(first.first?.changed ?? [], record)
    #expect(
      second.map(\.reason)
        == [isSilent ? .silent(Self.url("a"), days: 9) : .refuses(Self.url("a"), posts: 4, words: "")])
    let last = second.first?.changed ?? []
    #expect(OwnRelays.problem(with: last) == nil && Self.lines(last, record).isEmpty)
  }

  /// Everybody is read where they write, so only "My relays only" misses anybody.
  @Test func whereThePeopleWriteIsAReasonWithTheOwnRelaysAlone() {
    let list = [Self.entry("a"), Self.entry("b")]
    let writers = [["x"], ["x", "y"], ["x"], ["y"], ["x", "a"]].map { $0.map(Self.url) }
    let record: (inout RelayRecord) -> Void = {
      ($0.writers, $0.offered) = (writers, [Self.url("x"), Self.url("y")])
    }
    #expect(Self.lines(list, record).isEmpty)
    let lines = Self.lines(list) {
      record(&$0)
      $0.readsOwnRelays = true
    }
    #expect(lines.map(\.reason) == [.unread(Self.url("x"), people: 3)])
    #expect(lines.first?.changed == list + [Self.entry("x", write: false)])
  }

  /// With the own relays alone, one more to read from brings people who are read nowhere else: it is not taken back.
  @Test func aRelayAddedForThePeopleOnItStays() {
    let list = ["a", "b", "c", "d"].map { Self.entry($0) }
    let record: (inout RelayRecord) -> Void = {
      ($0.writers, $0.offered) = (Array(repeating: [Self.url("x")], count: 3), [Self.url("x")])
      $0.readsOwnRelays = true
    }
    let lines = Self.lines(list, record)
    #expect(lines.map(\.reason) == [.unread(Self.url("x"), people: 3)])
    let taken = Self.lines(lines.first?.changed ?? [], record)
    #expect(taken.isEmpty)
  }

  /// The first four of the list stay, unless one of them does not answer.
  @Test func moreThanFourAreCutToFour() {
    let list = ["a", "b", "c", "d", "e", "f"].map { Self.entry($0) }
    let lines = Self.lines(list) { $0.silent = [Self.url("b"): 2, Self.url("c"): 1] }
    #expect(lines.map(\.reason) == [.many(.writing, count: 6), .many(.reading, count: 6)])
    let written = lines[0].changed
    #expect(written.filter(\.write).map(\.url) == ["a", "c", "d", "e"].map { Self.url($0).string })
    #expect(written.count == 6 && written.allSatisfy(\.read), "what they are read for stays")
    #expect(RelayAdvice.lines(for: written, knowing: RelayRecord()).map(\.reason) == [.many(.reading, count: 6)])
  }

  @Test func threeLinesAtOnceWithoutThosePutAway() {
    let list = ["a", "b", "c", "d", "e"].map { Self.entry($0) }
    var record = RelayRecord()
    for name in ["a", "b"] { record.silent[Self.url(name)] = 8 }
    let lines = RelayAdvice.lines(for: list, knowing: record)
    #expect(lines.count == 3)
    let left = RelayAdvice.lines(for: list, knowing: record, resting: [lines[0].id])
    #expect(left.map(\.reason) == [lines[1].reason, .many(.writing, count: 5), .many(.reading, count: 5)])
  }
}
