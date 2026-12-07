import UIKit

/// Pull-to-refresh (decision 0002: new in the container in M2b-6a): pulling the list down past its top by
/// `refreshPullDistance` and lifting the finger refreshes the source, which shows what waits under rule R11 (a real
/// source also fetches the newest page). No content inset changes, during the pull or after it: the placeholder
/// (`TimelineRefreshPlaceholder`) sits in the area the pull reveals above the first row, and the list bounces back
/// as from any overscroll, so the refresh cannot move the anchor by an inset change. What it applies is compensated
/// like any batch: the post being read does not move.
extension CollectionTimelineController {
  /// How far past its top the list must be pulled when the finger lifts.
  static let refreshPullDistance: CGFloat = 72

  /// How far the list is pulled down past its top now (0 when it is not).
  var pullDistance: CGFloat {
    guard let collectionView else { return 0 }
    return max(0, -(collectionView.contentOffset.y + collectionView.adjustedContentInset.top))
  }

  /// The finger lifts: refreshes when the list was pulled far enough.
  func didEndDragging() {
    guard pullDistance >= Self.refreshPullDistance else { return }
    log("refresh", detail: "pulled \(pullDistance)")
    source.refresh()
  }

  /// Adds the placeholder above the first row (content coordinates; it scrolls with the content).
  func installRefreshPlaceholder() {
    guard let collectionView else { return }
    let placeholder = TimelineRefreshPlaceholder()
    collectionView.addSubview(placeholder)
    refreshPlaceholder = placeholder
    layoutRefreshPlaceholder()
  }

  func layoutRefreshPlaceholder() {
    guard let collectionView, let refreshPlaceholder else { return }
    let height = TimelineRefreshPlaceholder.height
    let frame = CGRect(x: 0, y: -height, width: collectionView.bounds.width, height: height)
    if refreshPlaceholder.frame != frame { refreshPlaceholder.frame = frame }
    refreshPlaceholder.update(armed: pullDistance >= Self.refreshPullDistance)
  }
}
