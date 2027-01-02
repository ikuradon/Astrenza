import HomeTimeline
import SwiftUI

/// How the posts of a list look, chosen under "Display" (docs/spec.md, "Display"). All parts change how high a row
/// is, so the heights a timeline measured belong to one look as they belong to one text size (`RowHeightCache.Key`).
struct RowLook: Hashable {
  /// The room between posts and between the parts of one. `TimelineLayoutPolicy` has the numbers of the normal one.
  enum Density: String, CaseIterable {
    case roomy, normal, compact
  }

  /// How much of the text's width the pictures and videos take. A link card keeps its width: its picture gets lower.
  enum Pictures: String, CaseIterable {
    case large, medium, small

    var scale: CGFloat {
      switch self {
      case .large: 1
      case .medium: 0.75
      case .small: 0.5
      }
    }
  }

  /// The buttons under a post. Without them their signs stand before its time (`PostSigns`), and what they do is in the
  /// menu of a long press. The opened post of a detail has them always.
  enum Buttons: String, CaseIterable {
    case shown, hidden
  }

  var density = Density.normal
  var pictures = Pictures.large
  var buttons = Buttons.shown
  /// "Nothing but text": the words of a post alone (`PlainPost`). Only Home's lists have it.
  private(set) var isPlain = false

  var plain: RowLook {
    var look = self
    (look.isPlain, look.buttons) = (true, .hidden)
    return look
  }

  /// Above a post, and below one without buttons.
  var margin: CGFloat { pick(18, TimelineLayoutPolicy.postMargin, 8) }
  /// Between the names, the text with what belongs to it, and the buttons.
  var partSpacing: CGFloat { pick(9, TimelineLayoutPolicy.postPartSpacing, 3) }
  /// Between the text, the pictures and the cards.
  var bodySpacing: CGFloat { pick(11, TimelineLayoutPolicy.postBodySpacing, 6) }
  /// In a row of Mentions: above the sentence where it has a line of its own, and above the card.
  var sentenceSpacing: CGFloat { pick(10, TimelineLayoutPolicy.activitySentenceSpacing, 4) }
  var activityCardSpacing: CGFloat { pick(13, TimelineLayoutPolicy.activityCardSpacing, 7) }
  /// Of the buttons' height.
  var barScale: CGFloat { pick(1.15, 1, 0.85) }

  /// Below a post: the buttons under it bring room of their own.
  func foot(of post: HomePost) -> CGFloat {
    let hasButtons = buttons == .shown && !post.mute.isOneLine && post.activity == nil
    return hasButtons ? TimelineLayoutPolicy.postBottomPadding : margin
  }

  private func pick(_ roomy: CGFloat, _ normal: CGFloat, _ compact: CGFloat) -> CGFloat {
    switch density {
    case .roomy: roomy
    case .normal: normal
    case .compact: compact
    }
  }
}

extension EnvironmentValues {
  @Entry var rowLook = RowLook()
}
