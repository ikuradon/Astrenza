import AstrenzaCore
import NostrKit
import NostrTestSupport
import RelayCore
import StoreCore
import Testing

@testable import SyncCore

/// Coverage for any kinds and tag shape (decision 0005, section 2): a recorded shape covers a query only when every
/// event the query matches, it matches too.
struct ShapeCoverageTests {
  typealias Fix = SyncFixtures
  static let alice = Fix.authors[0].publicKey
  static let bob = Fix.authors[1].publicKey

  static func shape(
    ids: [EventID]? = nil, authors: [PublicKey]? = nil, kinds: [Int]? = nil, tags: [String: [String]] = [:]
  ) -> FilterShape {
    Filter(ids: ids, authors: authors, kinds: kinds, tagValues: tags).shape
  }

  static func interval(_ shape: FilterShape, _ range: ClosedRange<Int64>, on relay: RelayURL = Fix.relayA)
    -> CoverageInterval
  {
    CoverageInterval(relay: relay, shape: shape, since: range.lowerBound, until: range.upperBound)
  }

  // MARK: - Implication

  /// A query with no authors (a hashtag) is covered only by recorded shapes with no authors: a shape naming authors
  /// holds only their events.
  @Test func aQueryWithoutAuthorsIsCoveredOnlyByShapesWithoutAuthors() {
    let hashtag = Self.shape(kinds: [1], tags: ["t": ["nostr"]])
    #expect(ShapeCoverage.implies(Self.shape(kinds: [1], tags: ["t": ["nostr"]]), hashtag))
    #expect(ShapeCoverage.implies(Self.shape(kinds: [1, 6], tags: ["t": ["nostr", "swift"]]), hashtag))
    #expect(!ShapeCoverage.implies(Self.shape(authors: [Self.alice], kinds: [1], tags: ["t": ["nostr"]]), hashtag))
    #expect(!ShapeCoverage.implies(Self.shape(authors: [Self.alice, Self.bob], kinds: [1]), Self.shape(kinds: [1])))
  }

  /// A recorded shape with a tag condition the query lacks holds only the events with that tag: it never covers it.
  @Test func aRecordedTagTheQueryLacksNeverCoversIt() {
    let recorded = Self.shape(authors: [Self.alice], kinds: [1], tags: ["t": ["nostr"]])
    #expect(!ShapeCoverage.implies(recorded, Self.shape(authors: [Self.alice], kinds: [1])))
    #expect(!ShapeCoverage.implies(recorded, Self.shape(authors: [Self.alice], kinds: [1], tags: ["p": ["x"]])))
    #expect(!ShapeCoverage.implies(recorded, Self.shape(kinds: [1], tags: ["t": ["nostr"]])))
    // A value of the query's tag outside the recorded values: those events were not asked for.
    #expect(
      !ShapeCoverage.implies(recorded, Self.shape(authors: [Self.alice], kinds: [1], tags: ["t": ["nostr", "x"]])))
  }

  /// A condition only the query has narrows the query: the broader recorded shape covers it.
  @Test func aConditionOnlyTheQueryHasNarrowsIt() {
    let recorded = Self.shape(authors: [Self.alice], kinds: [1, 5, 6])
    #expect(ShapeCoverage.implies(recorded, Self.shape(authors: [Self.alice], kinds: [1], tags: ["t": ["nostr"]])))
    #expect(ShapeCoverage.implies(Self.shape(authors: [Self.alice]), Self.shape(authors: [Self.alice], kinds: [7])))
    #expect(ShapeCoverage.implies(Self.shape(kinds: [1]), Self.shape(authors: [Self.bob], kinds: [1])))
  }

  /// What a search found says nothing of the same filter without its words, of other words, nor the other way round.
  @Test func theWordsOfASearchCoverOnlyThemselves() {
    let words = { (text: String?) in Filter(kinds: [1], search: text).shape }
    #expect(ShapeCoverage.implies(words("cats"), words("cats")))
    #expect(!ShapeCoverage.implies(words("cats"), words(nil)) && !ShapeCoverage.implies(words(nil), words("cats")))
    #expect(!ShapeCoverage.implies(words("cats"), words("cats ")) && words("cats") != words("Cats"))
    #expect(!ShapeCoverage.implies(words("caf\u{e9}"), words("cafe\u{301}")), "compared byte by byte")
  }

  /// Kinds: the query's kinds must be among the recorded ones; a query without kinds asks for every kind.
  @Test func theQuerysKindsMustBeAmongTheRecordedOnes() {
    let recorded = Self.shape(authors: [Self.alice], kinds: [1, 5, 6])
    #expect(ShapeCoverage.implies(recorded, Self.shape(authors: [Self.alice], kinds: [1, 6])))
    #expect(!ShapeCoverage.implies(recorded, Self.shape(authors: [Self.alice], kinds: [1, 7])))
    #expect(!ShapeCoverage.implies(recorded, Self.shape(authors: [Self.alice])))
  }

  /// Authors are judged one by one: a shape covers each author it names, not one it does not.
  @Test func authorsAreJudgedOneByOne() {
    let recorded = Self.shape(authors: [Self.alice], kinds: [1, 5, 6])
    let query = Self.shape(authors: [Self.alice, Self.bob], kinds: [1, 5, 6])
    #expect(ShapeCoverage.implies(recorded, query, author: Self.alice))
    #expect(!ShapeCoverage.implies(recorded, query, author: Self.bob))
    #expect(!ShapeCoverage.implies(recorded, query), "the whole query names an author the shape does not")
    // An author the query does not name is not judged for it.
    #expect(!ShapeCoverage.implies(recorded, Self.shape(authors: [Self.bob], kinds: [1]), author: Self.alice))
  }

  /// Ids need no coverage: an ids shape neither covers nor is covered, and is never recorded.
  @Test func idsShapesNeitherCoverNorAreRecorded() {
    let id = Fix.notes(0, count: 1)[0].id
    #expect(!ShapeCoverage.implies(Self.shape(ids: [id]), Self.shape(ids: [id])))
    #expect(!ShapeCoverage.implies(Self.shape(kinds: [1]), Self.shape(ids: [id], kinds: [1])))
    var coverage = ShapeCoverage()
    coverage.record(Self.interval(Self.shape(ids: [id]), 0...100))
    #expect(coverage.ranges.isEmpty)
  }

  /// Tag values compare by bytes: the NFD spelling of a value the NFC spelling was recorded under is another value.
  @Test func tagValuesCompareByBytes() {
    let composed = "caf\u{E9}"
    let decomposed = "cafe\u{301}"
    #expect(composed == decomposed, "Swift calls them equal")
    let recorded = Self.shape(kinds: [1], tags: ["t": [composed]])
    #expect(ShapeCoverage.implies(recorded, Self.shape(kinds: [1], tags: ["t": [composed]])))
    #expect(!ShapeCoverage.implies(recorded, Self.shape(kinds: [1], tags: ["t": [decomposed]])))
  }

  // MARK: - Ranges

  /// The covered ranges are the union over the shapes that imply the query, on that relay only.
  @Test func coveredRangesAreTheUnionOfImplyingShapesOnTheRelay() {
    var coverage = ShapeCoverage()
    coverage.record(Self.interval(Self.shape(authors: [Self.alice], kinds: [1, 5, 6]), 100...200))
    coverage.record(Self.interval(Self.shape(kinds: [1]), 201...300))
    coverage.record(Self.interval(Self.shape(authors: [Self.alice], kinds: [1], tags: ["t": ["x"]]), 400...500))
    coverage.record(Self.interval(Self.shape(authors: [Self.alice], kinds: [1]), 600...700, on: Fix.relayB))
    let query = Self.shape(authors: [Self.alice], kinds: [1])
    #expect(coverage.covered(query, author: Self.alice, on: Fix.relayA) == [100...300])
    #expect(coverage.covered(query, author: Self.alice, on: Fix.relayB) == [600...700])
    #expect(coverage.covered(Self.shape(kinds: [1]), on: Fix.relayA) == [201...300])
  }

  /// The home snapshot judges with the same rule: over many shapes it covers exactly those that imply the query of
  /// their own authors and the home kinds.
  @Test func theHomeSnapshotUsesTheSameRule() {
    var generator = SplitMix(seed: 7)
    let home = CoverageSnapshot(kinds: SyncConfig().kinds)
    let kindChoices: [[Int]?] = [nil, [1], [1, 5, 6], [1, 5, 6, 7], [0], [5, 6]]
    let tagChoices: [[String: [String]]] = [[:], ["t": ["a"]], ["p": ["b", "c"]]]
    for _ in 0..<500 {
      let authors: [PublicKey]? =
        generator.next() % 4 == 0 ? nil : Array(Fix.authors.prefix(Int(generator.next() % 3) + 1).map(\.publicKey))
      let shape = Self.shape(
        authors: authors, kinds: kindChoices[Int(generator.next() % UInt64(kindChoices.count))],
        tags: tagChoices[Int(generator.next() % UInt64(tagChoices.count))])
      let expected =
        shape.ids == nil && shape.tagValues.isEmpty && shape.authors != nil
        && (shape.kinds.map { Set(home.kinds).isSubset(of: $0) } ?? true)
      #expect(home.covers(shape) == expected, "\(shape)")
    }
  }

  /// Loaded from the store: every shape of each relay and its intervals.
  @Test func loadsEveryShapeFromTheStore() throws {
    var store = InMemoryStore()
    let tagged = Self.shape(kinds: [1], tags: ["t": ["nostr"]])
    let authored = Self.shape(authors: [Self.alice], kinds: [1, 5, 6])
    for (shape, range): (FilterShape, ClosedRange<Int64>) in [(tagged, 10...20), (authored, 30...40)] {
      store.recordFilterShape(shape, relay: Fix.relayA, account: Fix.account)
      store.recordCompleted(Self.interval(shape, range), account: Fix.account)
    }
    let coverage = try ShapeCoverage.load(from: store, account: Fix.account, relays: [Fix.relayA])
    #expect(coverage.covered(tagged, on: Fix.relayA) == [10...20])
    #expect(
      coverage.covered(Self.shape(authors: [Self.alice], kinds: [1]), author: Self.alice, on: Fix.relayA) == [30...40])
  }
}

/// A small seeded generator for the property tests.
struct SplitMix {
  var state: UInt64
  init(seed: UInt64) { state = seed }
  mutating func next() -> UInt64 {
    state &+= 0x9E37_79B9_7F4A_7C15
    var value = state
    value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
    value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
    return value ^ (value >> 31)
  }
}
