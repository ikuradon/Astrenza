import UIKit

/// A vertical stack of full-width items with heights supplied by the owner (measured or estimated).
/// The layout never asks cells for their size, so nothing on screen moves except through
/// `setHeights(_:)`, which the controller always pairs with an anchor-preserving offset change.
@MainActor
final class TimelineStackLayout: UICollectionViewLayout {
  private(set) var heights: [CGFloat] = []
  /// `tops[i]` is the top of item `i`; `tops[count]` is the content height.
  private(set) var tops: [CGFloat] = [0]
  private var width: CGFloat = 0
  /// Lowest and highest item index handed to UIKit since the last full invalidation. UIKit keeps the
  /// attributes it was given and does not ask again when an item scrolls back into view, so a height change
  /// must invalidate every handed item it moves, however far from the viewport.
  private var handed: ClosedRange<Int>?
  /// Whether `commitHeightChanges` invalidates the handed items it moves (`false` only for the
  /// `nearInvalidation` probe sensitivity mutant, which restores the earlier defect).
  var invalidatesHandedItems = true
  /// Whether `commitHeightChanges` reports the content height to UIKit as the layout's own (`false` only in
  /// `LayoutContentSizeTests`, which restores the earlier defect: only the pending change reported).
  var reportsLayoutContentSize = true
  /// Whether `commitHeightChanges` measures that difference from the height UIKit holds (`heldHeight`); `false` only for
  /// the `staleContentSize` probe sensitivity mutant, which measures it from `collectionView.contentSize` again.
  var reportsAgainstHeldHeight = true
  /// The content height UIKit holds: what it last read from `collectionViewContentSize`, plus every size adjustment
  /// reported since.
  private var heldHeight: CGFloat?
  /// Blank space below the last row (decision 0002, "End of a list"): the part of the content a change near the end
  /// took away that the offset still needs, so UIKit does not clamp the offset and move the post being read. Not a row:
  /// no item, index or frame covers it; only the content height includes it. The controller sets it.
  private(set) var endSpace: CGFloat = 0

  var count: Int { heights.count }

  /// The rows' height and the end space below them: the content height UIKit is given.
  var contentHeight: CGFloat { tops[heights.count] + endSpace }

  /// Sets the end space. UIKit learns of it with the next commit (`commitHeightChanges`, `commitContentSize`) or, in a
  /// batch update, when it reads the content size after the batch.
  func setEndSpace(_ space: CGFloat) {
    endSpace = max(0, space)
  }

  /// Reports the content height alone (an end space change with no height change), against the height UIKit holds.
  func commitContentSize() {
    guard collectionView != nil, let held = heldHeight, held != contentHeight else { return }
    let context = UICollectionViewLayoutInvalidationContext()
    context.contentSizeAdjustment = CGSize(width: 0, height: contentHeight - held)
    heldHeight = contentHeight
    invalidateLayout(with: context)
  }

  func setHeights(_ heights: [CGFloat]) {
    self.heights = heights
    var tops = [CGFloat](repeating: 0, count: heights.count + 1)
    var total: CGFloat = 0
    for (index, height) in heights.enumerated() {
      tops[index] = total
      total += height
    }
    tops[heights.count] = total
    self.tops = tops
    pendingFirstChange = nil
    pendingSizeAdjustment = 0
    invalidateLayout()
  }

  /// Changes some heights in place (same item count) and restacks from the first changed index.
  /// The collection view learns about it in `commitHeightChanges(offsetAdjustment:)`, which the
  /// controller calls once per anchor-preserving change.
  func updateHeights(_ changes: [Int: CGFloat]) {
    guard let first = changes.keys.min() else { return }
    let oldTotal = tops[heights.count]
    for (index, height) in changes { heights[index] = height }
    var total = tops[first]
    for index in first..<heights.count {
      tops[index] = total
      total += heights[index]
    }
    tops[heights.count] = total
    pendingFirstChange = min(pendingFirstChange ?? first, first)
    pendingSizeAdjustment += total - oldTotal
  }

  /// First changed index and content height change not yet reported to the collection view.
  private var pendingFirstChange: Int?
  private var pendingSizeAdjustment: CGFloat = 0

  var hasPendingHeightChanges: Bool { pendingFirstChange != nil }

  /// Reports pending height changes to the collection view in one invalidation that also moves the
  /// content by `offsetAdjustment` (the anchor compensation), so the offset change happens inside the
  /// collection view's own layout update instead of as a separate `contentOffset` set.
  /// Only the items whose frames changed near the visible region are invalidated.
  func commitHeightChanges(offsetAdjustment: CGFloat) {
    guard let first = pendingFirstChange, let collectionView else { return }
    pendingFirstChange = nil
    let context = UICollectionViewLayoutInvalidationContext()
    let bounds = collectionView.bounds
    let reach = bounds.height * 2
    // Items moved from `first` on; the collection view only needs the ones it may show (before and
    // after the offset change), everything else is asked for again when it scrolls into view.
    let near = indices(
      from: min(bounds.minY, bounds.minY + offsetAdjustment) - reach,
      to: max(bounds.maxY, bounds.maxY + offsetAdjustment) + reach)
    let lower = max(first, near.lowerBound)
    if lower < near.upperBound {
      context.invalidateItems(at: (lower..<near.upperBound).map { IndexPath(item: $0, section: 0) })
    }
    if first < heights.count { context.invalidateItems(at: [IndexPath(item: first, section: 0)]) }
    if invalidatesHandedItems, let handed {
      let low = max(first, handed.lowerBound)
      let high = min(handed.upperBound, heights.count - 1)
      if low <= high { context.invalidateItems(at: (low...high).map { IndexPath(item: $0, section: 0) }) }
    }
    context.contentOffsetAdjustment = CGPoint(x: 0, y: offsetAdjustment)
    // UIKit adds the size adjustment to the content size it holds, and clamps the offset into the result. After a
    // full `setHeights` that size is stale until UIKit's next layout pass (it re-reads `collectionViewContentSize`
    // only then), so the pending change alone would clamp an offset already past the old end: a relaunch restore,
    // placed in the first layout pass of 200 rows, was moved back near the top for a few frames (decision 0002,
    // "Reading position and unread badge"). Reporting the difference to the layout's own height gives UIKit the
    // layout's content size in every case. The difference is taken from the height UIKit holds, not from
    // `collectionView.contentSize`: right after a structural batch (`performBatchUpdates`) UIKit already holds the new
    // height while `contentSize` still reads the old one until the next layout pass, so a difference taken from it
    // counts the batch's change twice: after a batch that removes many rows, the measure that follows clamps the
    // offset into a size far below the rows' height and moves the post being read.
    let held =
      reportsAgainstHeldHeight ? heldHeight ?? collectionView.contentSize.height : collectionView.contentSize.height
    let height = reportsLayoutContentSize ? contentHeight - held : pendingSizeAdjustment
    heldHeight = heldHeight.map { $0 + height }
    context.contentSizeAdjustment = CGSize(width: 0, height: height)
    pendingSizeAdjustment = 0
    invalidateLayout(with: context)
  }

  func top(of index: Int) -> CGFloat {
    tops[min(max(index, 0), heights.count)]
  }

  func frame(of index: Int) -> CGRect {
    CGRect(x: 0, y: tops[index], width: width, height: heights[index])
  }

  /// Index of the first item whose bottom is below `y`, or `count`.
  func firstIndex(endingBelow y: CGFloat) -> Int {
    var low = 0
    var high = heights.count
    while low < high {
      let mid = (low + high) / 2
      if tops[mid + 1] > y { high = mid } else { low = mid + 1 }
    }
    return low
  }

  /// Indices of items intersecting `minY..<maxY`.
  func indices(from minY: CGFloat, to maxY: CGFloat) -> Range<Int> {
    let first = firstIndex(endingBelow: minY)
    var end = first
    while end < heights.count && tops[end] < maxY { end += 1 }
    return first..<end
  }

  /// Records items whose attributes UIKit now holds.
  private func hand(_ range: Range<Int>) {
    guard let first = range.first, let last = range.last else { return }
    handed = handed.map { min($0.lowerBound, first)...max($0.upperBound, last) } ?? first...last
  }

  // MARK: UICollectionViewLayout

  override func invalidateLayout(with context: UICollectionViewLayoutInvalidationContext) {
    // UIKit drops every attribute it holds on a full invalidation.
    if context.invalidateEverything { handed = nil }
    super.invalidateLayout(with: context)
  }

  override func prepare() {
    super.prepare()
    width = collectionView?.bounds.width ?? 0
  }

  override var collectionViewContentSize: CGSize {
    heldHeight = contentHeight
    return CGSize(width: width, height: contentHeight)
  }

  override func layoutAttributesForElements(in rect: CGRect) -> [UICollectionViewLayoutAttributes]? {
    let range = indices(from: rect.minY, to: rect.maxY)
    hand(range)
    return range.map(attributes(for:))
  }

  override func layoutAttributesForItem(at indexPath: IndexPath) -> UICollectionViewLayoutAttributes? {
    guard indexPath.item < heights.count else { return nil }
    hand(indexPath.item..<indexPath.item + 1)
    return attributes(for: indexPath.item)
  }

  // Inserts and removals are never animated: appearing and disappearing items use their final frames.
  override func initialLayoutAttributesForAppearingItem(at itemIndexPath: IndexPath)
    -> UICollectionViewLayoutAttributes?
  {
    layoutAttributesForItem(at: itemIndexPath)
  }

  override func finalLayoutAttributesForDisappearingItem(at itemIndexPath: IndexPath)
    -> UICollectionViewLayoutAttributes?
  {
    guard itemIndexPath.item < heights.count else { return nil }
    let attributes = attributes(for: itemIndexPath.item)
    attributes.alpha = 0
    return attributes
  }

  override func shouldInvalidateLayout(forBoundsChange newBounds: CGRect) -> Bool {
    newBounds.width != width
  }

  private func attributes(for index: Int) -> UICollectionViewLayoutAttributes {
    let attributes = UICollectionViewLayoutAttributes(forCellWith: IndexPath(item: index, section: 0))
    attributes.frame = frame(of: index)
    return attributes
  }
}
