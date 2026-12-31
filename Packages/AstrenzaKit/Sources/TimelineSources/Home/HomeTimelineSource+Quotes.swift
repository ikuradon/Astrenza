import Foundation
import HomeTimeline
import NostrKit
import TimelineRows

/// A quote among the words of its post (docs/spec.md, "A post in a list"). When its note comes late the card grows, and
/// the post's own words under it go down. With the top of the row on the screen that is one move under what the reader
/// looks at, as the posts under a row make it. With the top above the screen the reader is at those words, and the list
/// keeps the row's top, not them: so the card stays as it is until the row has left the screen (R11).
extension HomeTimelineSource {
  /// `post` as row `row` draws it, which shows `shown`: its people in the form they have (`queueForms`) unless it
  /// `reshapes`, and the quote card it has while another one waits.
  func asDrawn(_ post: HomePost, over shown: HomePost, in row: TimelineRowID, reshapes: Bool = false) -> HomePost {
    let post = reshapes ? post : post.inForm(of: shown)
    return changes.waitingLate.contains { $0.change == .quote(row) } ? post.keepingQuote(of: shown) : post
  }

  /// A resolve of post `id` changes the row's height now. What its quote has to do with that waits when the words under
  /// the card are being read; the rest of the resolve does not.
  func queueQuote(of id: EventID, now: Double) {
    let row = Self.rowID(id)
    guard hasOtherQuote(id), growthHold?.isOnScreen(.row(row)) == true, let rowPlacement,
      HomePost.isReadBelowItsTop(rowPlacement.rulerOffset(of: row))
    else { return }
    changes.waitLate(.quote(row), request: nil, time: now)
  }

  /// Whether a quote among the words of post `id` takes another height than its row shows.
  func hasOtherQuote(_ id: EventID) -> Bool {
    guard case .post(let shown) = modelsByID[Self.rowID(id)]?.content, let post = materializer.post(id) else {
      return false
    }
    return post.changesQuote(of: shown)
  }
}

extension HomePost {
  /// Whether a quote among the words takes another height than in `shown`, the row as it stands on the screen.
  func changesQuote(of shown: HomePost) -> Bool {
    HomeTimelineSource.layout(of: keepingQuote(of: shown)) != HomeTimelineSource.layout(of: self)
  }

  /// `offset`: from the top edge to the row's top. A row restored there may stand a fraction above it.
  static func isReadBelowItsTop(_ offset: CGFloat?) -> Bool { offset.map { $0 < -1 } ?? false }
}
