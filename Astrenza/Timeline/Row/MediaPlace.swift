import HomeTimeline
import SwiftUI
import UIKit

/// Where a post's media boxes are on the screen, for the full-screen viewer: its picture flies out of its box and back
/// into it, and the box is empty meanwhile. It is asked when the viewer opens and closes, never while the list scrolls,
/// and no row's height depends on it.
@MainActor @Observable
final class MediaPlace {
  private struct Loan: Equatable {
    let media: [HomeMedia]
    let index: Int
  }

  private var loan: Loan?
  @ObservationIgnored fileprivate weak var view: UIView?
  @ObservationIgnored fileprivate var layout: HomeMediaLayout?
  /// A cell shows one post after another.
  @ObservationIgnored fileprivate var media: [HomeMedia] = []

  nonisolated init() {}

  /// The box of the item's shown picture, in the window; `nil` when the list does not show it, or has none for it.
  func box(of item: MediaViewerItem) -> CGRect? {
    guard let view, view.window != nil, let layout, media == item.media else { return nil }
    let boxes = HomeMediaGeometry.tiles(layout, media: media, in: view.bounds.size)
    return boxes.indices.contains(item.index) ? view.convert(boxes[item.index], to: nil) : nil
  }

  func hasLent(_ index: Int, of media: [HomeMedia]) -> Bool { loan == Loan(media: media, index: index) }

  /// The viewer has the item's shown picture. With Reduce Motion nothing flies, and the box keeps it.
  func lend(_ item: MediaViewerItem) {
    if !UIAccessibility.isReduceMotionEnabled { loan = Loan(media: item.media, index: item.index) }
  }

  func giveBack() { loan = nil }
}

extension MediaPlace: Hashable {
  nonisolated static func == (one: MediaPlace, other: MediaPlace) -> Bool { one === other }
  nonisolated func hash(into hasher: inout Hasher) { hasher.combine(ObjectIdentifier(self)) }
}

/// An empty view behind the boxes, as large as they are together, that knows where it is.
struct MediaPlaceMark: UIViewRepresentable {
  let place: MediaPlace
  let layout: HomeMediaLayout
  let media: [HomeMedia]

  func makeUIView(context: Context) -> UIView {
    let view = UIView()
    view.isUserInteractionEnabled = false
    return view
  }

  func updateUIView(_ view: UIView, context: Context) {
    (place.view, place.layout, place.media) = (view, layout, media)
  }
}
