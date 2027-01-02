import AstrenzaCore
import NostrKit
import NostrTestSupport
import Testing

@testable import HomeTimeline

/// Which entries of Mentions share a row (docs/spec.md, "Mentions"). An entry is its second and what it is: `a` and `b`
/// are reactions to two posts, `A` a repost of the first one, and `-` anything with a row of its own.
struct HomeActivityRowsTests {
  private static let people = (0..<4).map { TestSigner(label: "activity-rows-\($0)").publicKey }

  private struct List {
    var rows: HomeActivityRows
    var added = HomeActivityRows.Added()

    init(_ grouping: HomeActivityGrouping = .adjacent, _ entries: String...) {
      rows = HomeActivityRows(grouping: grouping)
      add(entries)
    }

    /// One batch, each entry as `100a`, with who it is by and what with where that matters: `100a 1 +`.
    mutating func add(_ entries: String...) { add(entries) }

    mutating func add(_ entries: [String]) { added = rows.add(entries.compactMap(List.entry)) }

    private static func entry(_ text: String) -> HomeActivityRows.Entry? {
      let parts = text.split(separator: " ").map(String.init)
      guard let kind = parts[0].last, let second = Int64(parts[0].dropLast()) else { return nil }
      let person = parts.count > 1 ? Int(parts[1]) ?? 0 : Int(second) % 4
      var entry = HomeActivityRows.Entry(
        order: HomeOrder(createdAt: second, id: id(second)), person: people[person],
        sign: parts.count > 2 ? parts[2] : nil)
      switch kind {
      case "-": break
      case "A": entry.subject = .init(post: List.id(1), isRepost: true)
      default: entry.subject = .init(post: List.id(kind == "a" ? 1 : 2), isRepost: false)
      }
      return entry
    }

    static func id(_ number: Int64) -> EventID {
      let hex = String(number, radix: 16)
      guard let id = EventID(hex: String(repeating: "0", count: 64 - hex.count) + hex) else {
        preconditionFailure("an id of \(number)")
      }
      return id
    }

    mutating func remove(_ second: Int64) { _ = rows.remove(List.id(second)) }

    var inOrder: [HomeActivityRows.Row] { rows.rows.values.sorted { $0.place < $1.place } }

    /// The seconds in each row, from the top.
    var shown: [[Int64]] { inOrder.map { $0.entries.map(\.order.createdAt) } }
  }

  // MARK: The order alone

  /// Reactions to one post stand together whatever they are, and so do its reposts; a reply, a reaction to another post
  /// or a repost between two of them ends the row.
  @Test func whatStandsBetweenTwoEndsARow() {
    let list = List(.adjacent, "100a", "99a", "98b", "97a", "96A", "95A", "94-", "93-", "92A", "91b", "90b")
    #expect(list.shown == [[100, 99], [98], [97], [96, 95], [94], [93], [92], [91, 90]])
  }

  // MARK: Arrival

  /// One newer than all joins the first row when that is of its kind; else it stands above, and nothing else changes.
  @Test func aNewerOneJoinsTheFirstRowOrStandsAboveIt() {
    var list = List(.adjacent, "90a", "80a", "70b")
    let first = list.inOrder[0].name
    list.add("100a", "110a")
    #expect(list.shown == [[110, 100, 90, 80], [70]])
    #expect(list.inOrder[0].name == first, "the row the reader is at is the same one")
    #expect(list.inOrder[0].place.createdAt == 110)
    #expect(list.added.made.isEmpty)
    list.add("120b")
    list.add("130a")
    #expect(list.shown == [[130], [120], [110, 100, 90, 80], [70]])
  }

  /// A batch counts as a whole: a newcomer joins no row that something else of its batch cuts it off from.
  @Test func aBatchIsReadInItsOrder() {
    var list = List(.adjacent, "50a")
    list.add("80a", "70b", "60a")
    #expect(list.shown == [[80], [70], [60, 50]])
    list.add("30a", "40-")
    #expect(list.shown == [[80], [70], [60, 50], [40], [30]])
  }

  /// What comes late between two entries of a row goes in below that row, which stays whole. It joins the row when it is
  /// of its kind, and so does what lands right above or below one.
  @Test func aLateOneNeverSplitsARow() {
    var list = List(.adjacent, "100a", "80a", "60-", "40b")
    list.add("90-")
    #expect(list.shown == [[100, 80], [90], [60], [40]])
    list.add("85a")
    #expect(list.shown == [[100, 85, 80], [90], [60], [40]])
    list.add("70a", "50b", "30b")
    #expect(list.shown == [[100, 85, 80, 70], [90], [60], [50, 40, 30]])
  }

  /// A late row stands below the whole row it landed in, so what comes next to it there joins it, not a row of its own
  /// beside it.
  @Test func aLateOneJoinsTheRowItWouldShowBeside() {
    var list = List(.adjacent, "100a", "80a", "60-")
    list.add("90b")
    list.add("70b")
    #expect(list.shown == [[100, 80], [90, 70], [60]])
    list.add("95b")
    #expect(list.shown == [[100, 80], [95, 90, 70], [60]])
  }

  /// Two rows that stand are never put together, though nothing is left between them.
  @Test func twoRowsThatStandStayTwo() {
    var list = List(.adjacent, "100a", "90-", "80a")
    list.remove(90)
    list.rows.drop(List.id(90))
    #expect(list.shown == [[100], [80]])
    list.add("85a")
    #expect(list.shown == [[100, 85], [80]])
  }

  /// An older page goes on with the last row.
  @Test func aPageOfOlderOnesContinuesTheLastRow() {
    var list = List(.adjacent, "100-", "90a", "80a")
    list.add("70a", "60a", "50b", "40a")
    #expect(list.shown == [[100], [90, 80, 70, 60], [50], [40]])
    list.add("30a", "20a")
    #expect(list.shown == [[100], [90, 80, 70, 60], [50], [40, 30, 20]])
    #expect(list.added.made.isEmpty)
  }

  // MARK: Who is in a row

  /// Somebody with two emoji is one person, at the newer of them, and falls back to the older one when that goes.
  @Test func aPersonCountsOnce() {
    var list = List(.adjacent, "100a 1 fire", "90a 2 +", "80a 1 +", "70a 3 fire")
    #expect(list.inOrder[0].people.places.map(\.createdAt) == [100, 90, 70])
    #expect(list.inOrder[0].signs.places.map(\.createdAt) == [100, 90])
    list.remove(100)
    #expect(list.inOrder[0].people.places.map(\.createdAt) == [90, 80, 70])
    #expect(list.inOrder[0].signs.places.map(\.createdAt) == [90, 70])
    list.remove(90)
    list.remove(70)
    #expect(list.inOrder[0].people.count == 1)
  }

  /// One that is gone stands between nothing. Its row stays where it stood, also as the newest goes, until the list took
  /// the empty row away; somebody who comes before that is in it.
  @Test func oneThatWasTakenBackIsNotThere() {
    var list = List(.adjacent, "100a", "80a", "60-")
    list.remove(100)
    #expect(list.shown == [[80], [60]])
    list.add("90-")
    #expect(list.shown == [[80], [90], [60]], "the row did not move under the reader")
    list.remove(80)
    list.add("95a")
    #expect(list.shown == [[95], [90], [60]])
    list.remove(95)
    list.rows.drop(list.inOrder[0].name)
    #expect(list.shown == [[90], [60]])
  }

  /// A row draws nobody who was muted while it stood. With everybody muted it draws them all, dimmed, until somebody else
  /// comes.
  @Test func theMutedAreNotDrawn() {
    var list = List(.adjacent, "100a 1 fire", "90a 2 +")
    let name = list.inOrder[0].name
    list.rows.silence([List.id(100)], in: name)
    #expect(list.inOrder[0].people.places.map(\.createdAt) == [90])
    #expect(list.inOrder[0].signs.places.map(\.createdAt) == [90])
    list.rows.silence([List.id(100), List.id(90)], in: name)
    #expect(list.inOrder[0].people.places.map(\.createdAt) == [100, 90])
    list.add("110a 3 +")
    #expect(list.inOrder[0].people.places.map(\.createdAt) == [110])
    list.remove(100)
    list.remove(90)
    #expect(list.inOrder[0].people.places.map(\.createdAt) == [110])
  }

  /// The entry a row is named after can go and come back while the row stands: it is a row of its own then, with a name of
  /// its own.
  @Test func twoRowsNeverShareAName() {
    var list = List(.adjacent, "90a", "80a")
    list.add("100a")
    list.remove(90)
    list.add("95-", "85-")
    list.add("90a")
    #expect(list.shown == [[100, 80], [95], [90], [85]])
    #expect(Set(list.inOrder.map(\.name)).count == 4)
  }

  // MARK: The other groupings

  @Test func eachOnItsOwn() {
    var list = List(.each, "100a", "99a", "98A", "97A")
    list.add("110a", "96a")
    #expect(list.shown == [[110], [100], [99], [98], [97], [96]])
  }

  /// By post what stands between does not matter: reactions and reposts of one post are one row, at the newest, also when
  /// the older ones come later, as the next page does.
  @Test func byPostWhatStandsBetweenDoesNotMatter() {
    var list = List(.byPost, "100a 1 fire", "99-", "98A 2", "97b", "96a 1 +")
    #expect(list.shown == [[100, 98, 96], [99], [97]])
    #expect(list.inOrder[0].signs.places.map(\.createdAt) == [100, 98, 96], "a repost is a sign of its own")
    list.add("95A", "94b", "93-")
    #expect(list.shown == [[100, 98, 96, 95], [99], [97, 94], [93]])
  }

  /// A newer one does not pull up the row of its post, which may be what is being read: it begins another above, which the
  /// next ones join. When the list opens anew they are one.
  @Test func byPostARowIsNotPulledUp() {
    var list = List(.byPost, "90-", "80a", "70b", "60a")
    list.add("100a")
    #expect(list.shown == [[100], [90], [80, 60], [70]])
    list.add("105-")
    list.add("85A", "50a")
    #expect(list.shown == [[105], [100, 85, 50], [90], [80, 60], [70]])
    let (emptied, grown) = list.rows.gather()
    #expect(grown == [List.id(100)] && emptied == [List.id(80)])
    for row in emptied { list.rows.drop(row) }
    #expect(list.shown == [[105], [100, 85, 80, 60, 50], [90], [70]])
    list.remove(80)
    #expect(list.shown == [[105], [100, 85, 60, 50], [90], [70]])
  }

  // MARK: Whatever comes

  /// Whatever comes and goes, in whichever order: no row passes another, and everybody is in one row, among their kind.
  @Test(arguments: HomeActivityGrouping.allCases, 0..<40)
  func noRowEverPassesAnother(grouping: HomeActivityGrouping, seed: UInt64) {
    var random = SeededRandom(seed: seed)
    var list = List(grouping)
    var there: Set<Int64> = []
    // An entry that comes back is what it was.
    let kind = { (second: Int64) in Array("aabA-")[Int((second &* 31 &+ Int64(seed)) % 5)] }
    for _ in 0..<60 {
      let before = list.inOrder.map(\.name)
      if let gone = there.sorted().randomElement(using: &random), Int.random(in: 0..<4, using: &random) == 0 {
        there.remove(gone)
        list.remove(gone)
        for row in list.inOrder where row.entries.isEmpty && (row.subject == nil || Bool.random(using: &random)) {
          list.rows.drop(row.name)
        }
      } else {
        let batch = (0..<5).map { _ in Int64.random(in: 1...400, using: &random) }
        list.add(batch.filter { there.insert($0).inserted }.map { "\($0)\(kind($0))" })
      }
      let after = list.inOrder
      let standing = after.map(\.name).filter(before.contains)
      #expect(standing == before.filter(standing.contains))
      #expect(after.flatMap { $0.entries.map(\.order.createdAt) }.sorted() == there.sorted())
      for row in after {
        let kinds = Set(row.entries.map { kind($0.order.createdAt) })
        #expect(kinds.count <= 1 || (grouping == .byPost && kinds == ["a", "A"]))
        #expect(row.entries.allSatisfy { !($0.order < row.place) })
        #expect(row.subject != nil || row.entries.count <= 1)
      }
    }
  }
}
