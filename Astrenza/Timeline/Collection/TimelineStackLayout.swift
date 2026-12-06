import UIKit

/// A vertical stack of full-width items with heights supplied by the owner (measured or estimated).
/// The layout never asks cells for their size, so nothing on screen moves except through
/// `setHeights(_:)`, which the controller always pairs with an anchor-preserving offset change.
@MainActor
final class TimelineStackLayout: UICollectionViewLayout {
  private(set) var heights: [CGFloat] = []
  /// `tops[i]` is the top of item `i`; `tops[count]` is the content height.
  private var tops: [CGFloat] = [0]
  private var width: CGFloat = 0

  var count: Int { heights.count }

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
    invalidateLayout()
  }

  /// Changes some heights in place (same item count) and restacks from the first changed index.
  func updateHeights(_ changes: [Int: CGFloat]) {
    guard let first = changes.keys.min() else { return }
    for (index, height) in changes { heights[index] = height }
    var total = tops[first]
    for index in first..<heights.count {
      tops[index] = total
      total += heights[index]
    }
    tops[heights.count] = total
    invalidateLayout()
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

  // MARK: UICollectionViewLayout

  override func prepare() {
    super.prepare()
    width = collectionView?.bounds.width ?? 0
  }

  override var collectionViewContentSize: CGSize {
    CGSize(width: width, height: tops[heights.count])
  }

  override func layoutAttributesForElements(in rect: CGRect) -> [UICollectionViewLayoutAttributes]? {
    indices(from: rect.minY, to: rect.maxY).map(attributes(for:))
  }

  override func layoutAttributesForItem(at indexPath: IndexPath) -> UICollectionViewLayoutAttributes? {
    guard indexPath.item < heights.count else { return nil }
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
