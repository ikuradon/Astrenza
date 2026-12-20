import NostrKit
import RelayCore
import Testing

@testable import SyncCore

/// The missing pieces of a range per relay (`GapPieces`): cut where the set of missing authors changes, each naming
/// only the authors missing over all of it, in the order an end asks for.
struct GapPiecesTests {
  typealias Fix = SyncFixtures
  typealias Absence = SyncMachineLongAbsenceTests

  static func key(_ author: Int) -> PublicKey { Fix.authors[author].publicKey }

  /// Author 0 covered nowhere, author 1 over the upper half, author 2 over all of it.
  static let coverage = Absence.coverage([.init(1, Fix.relayA, 151...200), .init(2, Fix.relayA, 0...300)])

  @Test func piecesNameOnlyTheAuthorsMissingOverAllOfThem() {
    let plan = GapPieces.plan(
      range: 101...200, order: .oldestFirst, coverage: Self.coverage,
      relays: [Fix.relayA: [Self.key(0), Self.key(1), Self.key(2)]])
    #expect(
      plan[Fix.relayA] == [
        GapPiece(relay: Fix.relayA, authors: [Self.key(0), Self.key(1)], range: 101...150),
        GapPiece(relay: Fix.relayA, authors: [Self.key(0)], range: 151...200),
      ])
  }

  @Test func theNewerEndAsksTheNewestPieceFirst() {
    let plan = GapPieces.plan(
      range: 101...200, order: .newestFirst, coverage: Self.coverage,
      relays: [Fix.relayA: [Self.key(0), Self.key(1)]])
    #expect(plan[Fix.relayA]?.map(\.range) == [151...200, 101...150])
  }

  @Test func aRelayWithNothingMissingHasNoPiece() {
    let plan = GapPieces.plan(
      range: 101...200, order: .newestFirst, coverage: Self.coverage,
      relays: [Fix.relayA: [Self.key(2)], Fix.relayB: [Self.key(2)]])
    #expect(plan[Fix.relayA] == nil)
    #expect(plan[Fix.relayB]?.map(\.range) == [101...200], "coverage counts per relay")
  }

  /// A hole in the middle of an author's coverage is its own piece, and the covered stretch around it is in none.
  @Test func aCoveredStretchIsInNoPieceOfItsAuthor() {
    let coverage = Absence.coverage([.init(0, Fix.relayA, 101...130), .init(0, Fix.relayA, 171...200)])
    let plan = GapPieces.plan(
      range: 101...200, order: .oldestFirst, coverage: coverage, relays: [Fix.relayA: [Self.key(0)]])
    #expect(plan[Fix.relayA]?.map(\.range) == [131...170])
  }

  /// Pieces next to each other with the same authors are one piece; every second of the range a missing author has is
  /// in exactly one piece naming it.
  @Test func piecesCoverEveryMissingSecondOnce() {
    let coverage = Absence.coverage([
      .init(0, Fix.relayA, 120...140), .init(1, Fix.relayA, 130...160), .init(2, Fix.relayA, 100...110),
    ])
    let authors = [Self.key(0), Self.key(1), Self.key(2)]
    let pieces =
      GapPieces.plan(
        range: 100...200, order: .oldestFirst, coverage: coverage, relays: [Fix.relayA: authors])[Fix.relayA] ?? []
    for (index, author) in authors.enumerated() {
      let missing = GapReport.subtract(coverage.covered(author, on: Fix.relayA), from: 100...200)
      let asked = ClosedRange.merged(pieces.filter { $0.authors.contains(author) }.map(\.range))
      #expect(asked == missing, "author \(index)")
    }
    for (earlier, later) in zip(pieces, pieces.dropFirst()) {
      #expect(earlier.range.upperBound < later.range.lowerBound)
      #expect(earlier.authors != later.authors || earlier.range.upperBound + 1 < later.range.lowerBound)
    }
  }

  @Test func theOlderEndsSliceIsClampedToAnHourToADayAndToTheRange() {
    let range: ClosedRange<Int64> = 1_000...200_000
    #expect(GapFillRequest(range, end: .older(span: 10)).asked(unixNow: 300_000) == 1_000...4_600)
    #expect(GapFillRequest(range, end: .older(span: 7_200)).asked(unixNow: 300_000) == 1_000...8_200)
    #expect(GapFillRequest(range, end: .older(span: .max)).asked(unixNow: 300_000) == 1_000...87_400)
    #expect(GapFillRequest(1_000...2_000, end: .older(span: 3_600)).asked(unixNow: 300_000) == 1_000...2_000)
    #expect(GapFillRequest(range, end: .older(span: 3_600)).asked(unixNow: 2_000) == 1_000...2_000)
    #expect(GapFillRequest(range).asked(unixNow: 150_000) == 1_000...150_000)
    #expect(GapFillRequest(range).asked(unixNow: 500) == nil)
  }
}
