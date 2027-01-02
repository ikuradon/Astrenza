import SwiftUI

/// The distances between things. A distance that is none of these needs a reason where it is written.
public enum Space {
  public static let hair: CGFloat = 2
  public static let tight: CGFloat = 4
  public static let small: CGFloat = 6
  public static let usual: CGFloat = 8
  public static let roomy: CGFloat = 10
  public static let wide: CGFloat = 12
  public static let page: CGFloat = 16
  public static let apart: CGFloat = 24

  public static let all = [hair, tight, small, usual, roomy, wide, page, apart]

  // The margins that have a name.

  /// From the screen's edge to what lies over a page, and below it.
  public static let overlay = EdgeInsets(top: 0, leading: wide, bottom: usual, trailing: wide)
  /// Within a banner.
  public static let banner = EdgeInsets(top: roomy, leading: 14, bottom: roomy, trailing: 14)
  /// Within a pill that floats over a list.
  public static let pill = EdgeInsets(top: small, leading: wide, bottom: small, trailing: wide)
  /// Within a card, and within a chip at its sides.
  public static let card: CGFloat = roomy
  /// From an avatar to the words of a post, and to a person's names in a list of people.
  public static let besideAvatar: CGFloat = roomy
  public static let besidePerson: CGFloat = wide
}

public enum Corner {
  /// The part of a bar, a mark on a picture.
  public static let small: CGFloat = 4
  /// What stands in a row: pictures, cards, quotes, keys of a keyboard.
  public static let card: CGFloat = 8
  /// A box of a page, and what lies over one.
  public static let panel: CGFloat = 12
  /// What floats and may have two lines, and the bubble of a message. One line of it is a capsule.
  public static let bubble: CGFloat = 20

  public static let all = [small, card, panel, bubble]
}

/// How much of the screen takes a tap, which may be more than is drawn. Stands within a button's label, with a content
/// shape: around the button it only makes room.
public enum Tap: CaseIterable, Sendable {
  /// What stands alone.
  case usual
  /// Several beside each other: chips, the small buttons of a page.
  case chip
  /// Within a post. Nothing is smaller.
  case least

  /// How far beyond its edge something that floats takes taps.
  public static let reach: CGFloat = 8

  public var side: CGFloat {
    switch self {
    case .usual: 44
    case .chip: 32
    case .least: 28
    }
  }
}

extension View {
  /// For a button's label: it takes taps on a place of this size, at least.
  public func takesTaps(_ tap: Tap) -> some View {
    frame(minWidth: tap.side, minHeight: tap.side).contentShape(.rect)
  }

  /// The same as high as `tap` and no wider than its words, which stand in a line with others.
  public func takesTapsInLine(_ tap: Tap) -> some View {
    frame(minHeight: tap.side).contentShape(.rect)
  }
}

/// The sizes of avatars.
public enum AvatarSize {
  public static let mini: CGFloat = 16
  public static let small: CGFloat = 24
  public static let list: CGFloat = 32
  public static let row: CGFloat = 40
  public static let talk: CGFloat = 48
  public static let large: CGFloat = 72
}
