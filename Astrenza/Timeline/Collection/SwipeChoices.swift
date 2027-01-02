import AstrenzaDesign
import SwiftUI
import UIKit

/// What a swipe on a post can do (docs/spec.md, "Gestures and feedback"): what its buttons and its menu do.
enum SwipeAction: String, CaseIterable {
  case reply, repost, quote, react, emoji, zap, share, conversation, translate, copyAddress

  /// Beside the row while the finger is down.
  var symbol: String {
    switch self {
    case .reply: "arrowshape.turn.up.left.fill"
    case .repost: "arrow.2.squarepath"
    case .quote: "quote.bubble.fill"
    case .react: "heart.fill"
    case .emoji: "face.smiling"
    case .zap: "bolt.fill"
    case .share: "square.and.arrow.up"
    case .conversation: "text.bubble.fill"
    case .translate: "translate"
    case .copyAddress: "link"
    }
  }

  var color: UIColor {
    switch self {
    case .repost: .systemGreen
    case .react: .systemPink
    case .zap: .systemOrange
    case .reply, .quote, .emoji, .share, .conversation, .translate, .copyAddress: .appAccent
    }
  }
}

/// The four swipes: short and long, to the right and to the left.
struct SwipeChoices: Hashable {
  enum Place: String, CaseIterable {
    case shortRight, longRight, shortLeft, longLeft

    var isLong: Bool { self == .longRight || self == .longLeft }
  }

  /// How far the row has to go, in points.
  static let short: CGFloat = 64
  static let long: CGFloat = 168

  /// A short swipe without one does nothing, and a long one does what the short one does.
  private var actions: [Place: SwipeAction] = [
    .shortRight: .reply, .shortLeft: .repost, .longLeft: .conversation,
  ]

  init() {}

  subscript(place: Place) -> SwipeAction? {
    get { actions[place] }
    set { actions[place] = newValue }
  }

  /// What lifting the finger does after a movement of `x` points.
  func action(movedBy x: CGFloat) -> SwipeAction? {
    let (short, long) = sides(x)
    switch abs(x) {
    case ..<Self.short: return nil
    case ..<Self.long: return short
    default: return long ?? short
    }
  }

  /// The first thing a movement to that side comes to; nil: there is nothing on it, and the row stays.
  func nearest(towards x: CGFloat) -> SwipeAction? {
    let (short, long) = sides(x)
    return short ?? long
  }

  private func sides(_ x: CGFloat) -> (short: SwipeAction?, long: SwipeAction?) {
    x > 0 ? (self[.shortRight], self[.longRight]) : (self[.shortLeft], self[.longLeft])
  }

  /// Only what this post can do.
  func filter(_ isOffered: (SwipeAction) -> Bool) -> SwipeChoices {
    var choices = self
    choices.actions = actions.filter { isOffered($0.value) }
    return choices
  }

  // MARK: Kept

  /// Every place, the empty ones too: a later version may have another default for them.
  var stored: [String: String] {
    Dictionary(uniqueKeysWithValues: Place.allCases.map { ($0.rawValue, self[$0]?.rawValue ?? "") })
  }

  /// A place that is not named keeps its default, and so does one with a word this version does not know.
  init(stored: [String: String]) {
    for place in Place.allCases {
      guard let word = stored[place.rawValue] else { continue }
      if word.isEmpty { self[place] = nil } else if let action = SwipeAction(rawValue: word) { self[place] = action }
    }
  }
}
