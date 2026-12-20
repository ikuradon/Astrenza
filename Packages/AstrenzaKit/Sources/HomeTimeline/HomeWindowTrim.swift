/// What a trim of the window keeps (decision 0005, section 6, the bound): the newest posts, and the reader's
/// neighbourhood cut at the unloaded parts, so the window keeps its shape with at most one span. The rows are the
/// window's posts in order, the top stretch's first (`0..<top`), then the lower stretch's when a span lies between them.
public struct HomeWindowTrim: Hashable, Sendable {
  /// The newest posts kept, from the first row: the top stretch.
  public let newest: Range<Int>
  /// The neighbourhood kept apart from them, with the span above it: the lower stretch. `nil`: it reaches the newest
  /// posts, and the window is one stretch.
  public let around: Range<Int>?
  /// The store holds posts below the last row kept that no read has loaded.
  public let tailUnloaded: Bool

  /// The trim over a window of `top` rows in the top stretch and `lower` in the lower one (`nil`: no span), with the
  /// reader at row `reader`. It keeps the newest `newest` rows and `radius` rows above and below the reader inside the
  /// reader's stretch, widened to every row in `pinned` (rows on screen, waiting changes, held work). `nil` when a
  /// pinned row lies in the lower stretch while the reader is in the top one: no shape with one span keeps both, and
  /// the trim waits.
  public static func keep(
    top: Int, lower: Int?, tailUnloaded: Bool, reader: Int, pinned: [Int] = [], newest: Int = 100, radius: Int = 500
  ) -> HomeWindowTrim? {
    let count = top + (lower ?? 0)
    guard top >= 0, lower.map({ $0 >= 0 }) ?? true, (0..<count).contains(reader),
      pinned.allSatisfy({ (0..<count).contains($0) })
    else { return nil }
    let readerInTop = reader < top
    let stretch = readerInTop ? 0..<top : top..<count
    guard readerInTop ? pinned.allSatisfy({ $0 < top }) : true else { return nil }
    var low = max(stretch.lowerBound, reader - radius)
    var high = min(stretch.upperBound, reader + radius + 1)
    for row in pinned where stretch.contains(row) {
      low = min(low, row)
      high = max(high, row + 1)
    }
    var newestEnd = min(top, max(newest, 0))
    for row in pinned where !stretch.contains(row) { newestEnd = max(newestEnd, row + 1) }
    let below = high < count || (readerInTop && lower != nil) || tailUnloaded
    if readerInTop, low <= newestEnd {
      return HomeWindowTrim(newest: 0..<high, around: nil, tailUnloaded: below)
    }
    return HomeWindowTrim(newest: 0..<newestEnd, around: low..<high, tailUnloaded: below)
  }
}
