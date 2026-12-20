import Testing

@testable import HomeTimeline

/// The trim's keep rule (decision 0005, section 6, the bound) keeps the window's shape: the newest posts and one
/// neighbourhood of the reader inside its stretch, so what it drops between them is one span and what it drops below
/// them is the tail.
struct HomeWindowTrimTests {
  /// A deterministic generator (a linear congruential one), so every run checks the same windows.
  private struct Generator {
    var state: UInt64

    mutating func next(_ bound: Int) -> Int {
      state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
      return Int((state >> 33) % UInt64(max(bound, 1)))
    }
  }

  /// The example: the reader at row 1,500 of a 1,600-row top stretch above a span and a lower stretch. Rows 0 to 99
  /// and 1,000 to 1,599 stay; rows 100 to 999 become the span; the old span and lower stretch become the tail.
  @Test func theReaderLowInTheTopStretchKeepsOneSpan() {
    let trim = HomeWindowTrim.keep(top: 1_600, lower: 300, tailUnloaded: false, reader: 1_500)
    #expect(trim == HomeWindowTrim(newest: 0..<100, around: 1_000..<1_600, tailUnloaded: true))
  }

  /// A reader near the newest posts keeps one stretch; with nothing below what it keeps the tail stays as it was.
  @Test func aReaderNearTheNewestPostsKeepsOneStretch() {
    #expect(
      HomeWindowTrim.keep(top: 400, lower: nil, tailUnloaded: false, reader: 300)
        == HomeWindowTrim(newest: 0..<400, around: nil, tailUnloaded: false))
    #expect(
      HomeWindowTrim.keep(top: 2_000, lower: nil, tailUnloaded: false, reader: 550)
        == HomeWindowTrim(newest: 0..<1_051, around: nil, tailUnloaded: true))
  }

  /// A reader in the lower stretch keeps its neighbourhood cut at the span above it, and the newest posts.
  @Test func aReaderInTheLowerStretchWidensTheSpan() {
    let trim = HomeWindowTrim.keep(top: 300, lower: 1_400, tailUnloaded: false, reader: 300 + 200)
    #expect(trim == HomeWindowTrim(newest: 0..<100, around: 300..<1_001, tailUnloaded: true))
  }

  /// A row the trim must keep in the lower stretch while the reader is in the top one has no shape with one span: the
  /// trim waits.
  @Test func aPinnedRowAcrossTheSpanMakesTheTrimWait() {
    #expect(HomeWindowTrim.keep(top: 1_000, lower: 500, tailUnloaded: false, reader: 900, pinned: [1_200]) == nil)
  }

  /// Over many windows: never a second span, the lower stretch kept exactly with the span, each kept part inside one
  /// stretch, the newest posts, the reader and every pinned row kept, and the tail unloaded exactly when something
  /// below the last kept row was left.
  @Test func everyTrimKeepsTheShape() {
    var generator = Generator(state: 20_261_220)
    var checked = 0
    for _ in 0..<4_000 {
      let top = generator.next(2_500)
      let lower = generator.next(3) == 0 ? nil : generator.next(2_000)
      let count = top + (lower ?? 0)
      guard count > 0 else { continue }
      let reader = generator.next(count)
      let pinned = (0..<generator.next(4)).map { _ in max(0, min(count - 1, reader + generator.next(1_400) - 700)) }
      let tailUnloaded = generator.next(2) == 0
      guard
        let trim = HomeWindowTrim.keep(
          top: top, lower: lower, tailUnloaded: tailUnloaded, reader: reader, pinned: pinned, newest: 100, radius: 500)
      else {
        #expect(reader < top && pinned.contains { $0 >= top })
        continue
      }
      checked += 1
      let kept = [trim.newest] + [trim.around].compactMap { $0 }
      let stretches = [0..<top] + [lower.map { top..<(top + $0) }].compactMap { $0 }
      #expect(trim.newest.lowerBound == 0 && trim.newest.count >= min(100, top))
      #expect(
        kept.allSatisfy { part in
          stretches.contains { $0.lowerBound <= part.lowerBound && part.upperBound <= $0.upperBound }
        })
      #expect(([reader] + pinned).allSatisfy { row in kept.contains { $0.contains(row) } })
      if let around = trim.around {
        #expect(trim.newest.upperBound < around.lowerBound || (lower != nil && around.lowerBound >= top))
      }
      let last = kept.map(\.upperBound).max() ?? 0
      #expect(trim.tailUnloaded == (last < count || tailUnloaded || (lower != nil && last <= top)))
    }
    #expect(checked > 3_000)
  }
}
