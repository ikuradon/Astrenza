import Testing

@testable import TimelineSpikeKit

/// The half-screen rule (decision 0002, "Gap load"): which end a load row's tap loads, from the row's layout frame and
/// the viewport between the insets at the tap.
struct LoadEndTests {
  /// A viewport from 100 to 900: its middle is 500.
  private let viewport = ProbeViewport(minY: 100, maxY: 900)

  private func row(_ minY: Double, _ height: Double = 52) -> RowFrame {
    RowFrame(rowID: TimelineRowID("scan"), minY: minY, height: height)
  }

  @Test func aRowAtTheTopOfTheScreenLoadsTheOlderEnd() {
    #expect(LoadEnd.at(row: row(100), viewport: viewport) == .older)
  }

  @Test func aRowInTheUpperHalfLoadsTheOlderEndAndOneInTheLowerHalfTheNewerEnd() {
    #expect(LoadEnd.at(row: row(300), viewport: viewport) == .older)
    #expect(LoadEnd.at(row: row(600), viewport: viewport) == .newer)
    #expect(LoadEnd.at(row: row(848), viewport: viewport) == .newer)
  }

  /// The row's midpoint exactly at the viewport's middle loads the newer end, the one with no exception; a midpoint
  /// any amount above it loads the older end. No tolerance.
  @Test func aRowWhoseMidpointIsExactlyAtTheMiddleLoadsTheNewerEnd() {
    #expect(LoadEnd.at(row: row(474), viewport: viewport) == .newer)
    #expect(LoadEnd.at(row: row(474 - 1.0 / 1024), viewport: viewport) == .older)
    #expect(LoadEnd.at(row: row(474 + 1.0 / 1024), viewport: viewport) == .newer)
  }

  /// The midpoint, not the top or the bottom (the `endByEntryEdge` mutant's rule): a row whose top is above the middle
  /// but whose midpoint is below it loads the newer end, and a tall row whose bottom is below the middle but whose
  /// midpoint is above it loads the older end.
  @Test func theRowsMidpointDecidesNotAnEdge() {
    #expect(LoadEnd.at(row: row(480, 52), viewport: viewport) == .newer)
    #expect(LoadEnd.at(row: row(300, 360), viewport: viewport) == .older)
  }

  /// Layout coordinates far down a long list compare the same doubles.
  @Test func largeContentOffsetsCompareTheSameWay() {
    let far = ProbeViewport(minY: 1_000_000.25, maxY: 1_000_800.75)
    let middle = (far.minY + far.maxY) / 2
    #expect(LoadEnd.at(row: row(middle - 26), viewport: far) == .newer)
    #expect(LoadEnd.at(row: row(middle - 26.5), viewport: far) == .older)
  }
}
