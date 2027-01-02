import AstrenzaDesign
import TimelineSources
import UIKit

/// Says when it was laid out, which every change of its offset, its insets and its rows' heights leads to within the
/// same frame, and when a finger comes down on it.
final class TimelineCollectionView: UICollectionView {
  var laidOut: () -> Void = {}
  /// Before anything moves. A recognizer of its own for this would take part in who gets the touch.
  var touched: () -> Void = {}

  override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
    touched()
    RowPress.begins(event)
    return super.hitTest(point, with: event)
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    laidOut()
  }
}

/// A profile's banner and avatar (`ProfileTop`), put where its header's row is now. No row stands anywhere else for
/// them, and nothing here moves the list.
extension CollectionTimelineController {
  /// Runs whenever the list was laid out. Not from `scrollViewDidScroll`, which says nothing while the list compensates
  /// a change: the two would stay behind for a frame.
  func placeProfileTop() {
    guard let collectionView, let heightCache, layout.count == ids.count,
      let index = indexByID[ProfileListState.headerRowID], let row = source.row(ProfileListState.headerRowID)
    else { return }
    let top = profileTop ?? ProfileTop(list: collectionView, screen: view)
    if profileTop == nil {
      profileTop = top
      // Beside the list, on a phone that lies on its side. Its rows reach the top and the bottom of the window anyway.
      collectionView.clipsToBounds = false
    }
    let places = ProfileTopPlaces(
      header: layout.top(of: index) - collectionView.contentOffset.y, width: collectionView.bounds.width,
      bar: barInsets.top, barMiddle: middleOfBar, side: ProfileTopPlaces.side(heightCache.key.dynamicTypeSize),
      reducesMotion: UIAccessibility.isReduceMotionEnabled)
    top.place(places, row: row, in: collectionView, beside: besideList)
  }

  /// What the phone's edges leave free beside the list when it lies on its side. Not from where the list is in the
  /// window, which a swipe back moves.
  private var besideList: UIEdgeInsets {
    guard let window = view.window, let collectionView else { return .zero }
    let (left, right) = (window.safeAreaInsets.left, window.safeAreaInsets.right)
    guard abs(collectionView.bounds.width + left + right - window.bounds.width) < 1 else { return .zero }
    return UIEdgeInsets(top: 0, left: left, bottom: 0, right: right)
  }

  /// The middle of the bar's buttons, which stand at its top, from the top of the list. Without a bar, half of what
  /// lies above the rows.
  private var middleOfBar: CGFloat {
    guard let bar = navigationController?.navigationBar, let collectionView else { return barInsets.top / 2 }
    return bar.convert(bar.bounds, to: view).minY - collectionView.frame.minY + ButtonSize.round / 2
  }
}
