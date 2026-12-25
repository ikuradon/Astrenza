import HomeTimeline
import NostrKit
import SwiftUI
import UIKit

/// The media boxes of a post in a list, for the full-screen viewer: its picture flies out of its box and back into it,
/// and the box is empty meanwhile. They are known by the post, not by the view that was tapped: under the viewer a list
/// is built again, and a post of a conversation gets another place, each with new views.
struct MediaPlace: Hashable, Sendable {
  /// The row the boxes are in: the post's own, or that of the post which reposts or quotes it.
  let row: EventID
  let post: EventID
}

/// Where the media boxes of the lists are on the screen, and which of them the viewer emptied. It is asked for a box when
/// the viewer opens and closes, never while a list scrolls, and no row's height depends on it.
@MainActor @Observable
final class MediaBoxes {
  static let shared = MediaBoxes()

  private struct Loan: Equatable {
    let place: MediaPlace
    let index: Int
  }

  private var loan: Loan?
  @ObservationIgnored fileprivate let marks = NSHashTable<MediaPlaceView>.weakObjects()

  /// The box of the item's shown picture, in the window; `nil` when no list shows it, or has none for it.
  func box(of item: MediaViewerItem) -> CGRect? {
    guard let place = item.place, let mark = marks.allObjects.first(where: { $0.place == place && $0.isShown })
    else { return nil }
    // By the row's own media: the viewer can know more sizes, and a grid would be another one with them.
    let boxes = HomeMediaGeometry.tiles(mark.layout, media: mark.media, in: mark.bounds.size)
    return boxes.indices.contains(item.index) ? mark.convert(boxes[item.index], to: nil) : nil
  }

  func hasLent(_ index: Int, of place: MediaPlace) -> Bool { loan == Loan(place: place, index: index) }

  /// The viewer has the item's shown picture. With Reduce Motion nothing flies, and the box keeps it.
  func lend(_ item: MediaViewerItem) {
    guard let place = item.place, !UIAccessibility.isReduceMotionEnabled else { return }
    loan = Loan(place: place, index: item.index)
  }

  func giveBack() {
    if loan != nil { loan = nil }
  }
}

/// An empty view behind the boxes, as large as they are together, that knows where they are.
struct MediaPlaceMark: UIViewRepresentable {
  let place: MediaPlace
  let layout: HomeMediaLayout
  let media: [HomeMedia]

  func makeUIView(context: Context) -> MediaPlaceView {
    let view = MediaPlaceView(place, layout, media)
    MediaBoxes.shared.marks.add(view)
    return view
  }

  /// A cell shows one post after another.
  func updateUIView(_ view: MediaPlaceView, context: Context) {
    (view.place, view.layout, view.media) = (place, layout, media)
  }
}

final class MediaPlaceView: UIView {
  fileprivate var place: MediaPlace
  fileprivate var layout: HomeMediaLayout
  fileprivate var media: [HomeMedia]

  fileprivate init(_ place: MediaPlace, _ layout: HomeMediaLayout, _ media: [HomeMedia]) {
    (self.place, self.layout, self.media) = (place, layout, media)
    super.init(frame: .zero)
    isUserInteractionEnabled = false
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  /// Not in a cell the list hides until it needs it again, nor in one that only measures a row.
  fileprivate var isShown: Bool {
    window != nil && sequence(first: self as UIView, next: \.superview).allSatisfy { !$0.isHidden }
  }
}
