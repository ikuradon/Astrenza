import Foundation
import TimelineSources
import TimelineSpikeKit

/// Reserved sizes of the plan 4.5(a) layout policy. Heights are base values at the default Dynamic
/// Type size; `TimelineRowView` scales them with `@ScaledMetric`, so they are fixed for a given size.
enum TimelineLayoutPolicy {
  static let avatarSize: CGFloat = 40
  static let nameLineHeight: CGFloat = 22
  /// The synthetic rows' badge.
  static let nip05SlotWidth: CGFloat = 18
  /// The line under a name, on a home row, a profile's header and an opened post, and the place of the mark after an
  /// address: with the name line, a row's two lines are as high as its avatar.
  static let addressLineHeight: CGFloat = 18
  static let addressMarkWidth: CGFloat = 14
  static let replyContextHeight: CGFloat = 18
  /// The synthetic rows' repost header.
  static let repostHeaderHeight: CGFloat = 18
  /// A home repost (decision 0002, "Reposts"): the strip above the note it reposts (the repost icon in the avatar's
  /// column, the reposter's small avatar and name), the space below it, and the placeholder's status line (one line in
  /// every state, beside the slot of mobile data mode's load button).
  static let repostStripHeight: CGFloat = 20
  static let repostAvatarSize: CGFloat = 16
  static let repostStripSpacing: CGFloat = 6
  static let repostStatusLineHeight: CGFloat = 18
  static let showMoreHeight: CGFloat = 22
  static let contentWarningHeight: CGFloat = 64
  static let linkPreviewHeight: CGFloat = 72
  /// The synthetic rows' quote card.
  static let quoteCardHeight: CGFloat = 112
  /// A home quote card (decision 0002, "Quote cards"), sized to its note: its padding inside the border; the space
  /// above its text, its content warning's line and the line of its own quote, and above its media; the author line
  /// with its mini avatar; the text's lines before the ellipsis; the content warning's line with "Show", the small
  /// card's status line and the line of the note's own quote, each of one fixed height.
  static let quoteCardPadding: CGFloat = 10
  static let quoteCardSpacing: CGFloat = 6
  static let quoteMediaSpacing: CGFloat = 8
  static let quoteAuthorLineHeight: CGFloat = 20
  static let quoteAvatarSize: CGFloat = 16
  static let quoteLineLimit = 6
  static let quoteCoverLineHeight: CGFloat = 22
  static let quoteStatusLineHeight: CGFloat = 18
  static let quoteNestedLineHeight: CGFloat = 18
  /// The trailing slot of a quote's small card or a repost's placeholder, reserved in every state for the load button
  /// of mobile data mode (decision 0002, "Resolvers"), so the status line keeps its width.
  static let noteCardButtonSlotWidth: CGFloat = 28
  /// The row of a reaction, a repost or a zap in Mentions (`HomeActivityRow`): the line of people, as high as their
  /// avatars, with the sign of what they did before them; the space above the sentence where it has a line of its own,
  /// above a zap's amount and above the card (the first and the last as `RowLook` has them unless the user chose
  /// another spacing).
  static let activityAvatarSize: CGFloat = 30
  static let activityAvatarGap: CGFloat = 5
  static let activitySignSize: CGFloat = 19
  static let activitySignWidth: CGFloat = 22
  static let activityGap: CGFloat = 8
  static let activitySentenceSpacing: CGFloat = 7
  static let activityAmountSpacing: CGFloat = 4
  static let activityCardSpacing: CGFloat = 10
  static let actionBarHeight: CGFloat = 28
  static let gapRowHeight: CGFloat = 48
  /// A home gap row (UX-3): its range line and a line reserved for why its last load failed.
  static let homeGapRowHeight: CGFloat = 52
  /// Blank room below the last row of Home, part of its fixed height: the button that opens the composer and a banner lie
  /// over it, not over the row's own button. The same wherever that button was put, in the tab bar too: a choice in the
  /// settings changes no row.
  static let endRowRoom: CGFloat = ComposeButton.size + 84
  /// A profile header (decision 0002, "Profiles"; its top: `ProfileTopPlaces`): the avatar, the name line (the address
  /// line is a row's), the most lines of the bio before "more", the line of the website and the lightning address, the
  /// line of "more" and the follow count, and the tab bar. The bio and the line after it are there for who has them
  /// (`ProfileRoom`).
  static let profileAvatarSize: CGFloat = 72
  static let profileNameLineHeight: CGFloat = 28
  static let profileBioLines = 4
  static let profileFactLineHeight: CGFloat = 28
  static let profileMoreLineHeight: CGFloat = 28
  static let profileEntryHeight: CGFloat = 44
  static let profileTabBarHeight: CGFloat = 40
  /// Lines of a long text body before "show more".
  static let collapsedLineLimit = 6
  /// Lines of a post's text in a list; a longer one folds there, with "Read more" on a line of `readMoreHeight` that
  /// opens the post (docs/spec.md, "A post in a list").
  static let postLineLimit = 10
  static let readMoreHeight: CGFloat = 24
  /// Lines of an article's title in a list and in a card; its page shows all of it.
  static let articleTitleLineLimit = 3
  /// The room above a post, between its parts and between those of its body, as `RowLook` has it unless the user chose
  /// another one.
  static let postMargin: CGFloat = 12
  static let postPartSpacing: CGFloat = 6
  static let postBodySpacing: CGFloat = 8
  /// The action buttons under a post, tappable over the whole height, and the space below them.
  static let postActionBarHeight: CGFloat = 34
  static let postBottomPadding: CGFloat = 2

  /// A home post's media (decision 0002, "Content-sized rows"; the aspects are `HomeMediaLayout`'s): the gap between a
  /// grid's tiles, and a grid's frame, 16:9 at the column's width.
  static let mediaTileGap: CGFloat = 2
  static let mediaGridAspect: CGFloat = 16.0 / 9.0

  /// The synthetic rows' media (`MediaBox`). Default aspect (width / height) for media without `imeta dim` (owner
  /// decision, plan 4.5 a).
  static let defaultVideoAspect: CGFloat = 16.0 / 9.0
  static let defaultImageAspect: CGFloat = 4.0 / 3.0
  /// Very tall or very wide `dim` values are clamped to this aspect range (cropped to fit).
  static let aspectRange: ClosedRange<CGFloat> = 0.75...3.0

  /// Aspect of the single-media box, known before the media loads.
  static func mediaAspect(kind: MediaKind, dim: MediaDimension?) -> CGFloat {
    guard let dim, dim.width > 0, dim.height > 0 else {
      return kind == .video ? defaultVideoAspect : defaultImageAspect
    }
    let aspect = CGFloat(dim.width) / CGFloat(dim.height)
    return min(max(aspect, aspectRange.lowerBound), aspectRange.upperBound)
  }

  /// Aspect of the fixed gallery grid box by item count (owner decision, plan 4.5 a; recheck with real
  /// content).
  static func galleryAspect(count: Int) -> CGFloat {
    switch count {
    case 2: 2
    case 3: 3.0 / 2.0
    default: 1
    }
  }
}

extension TimelineRowContent {
  /// A row of a post's detail and a profile's header bring their own.
  var bringsMargins: Bool {
    switch self {
    case .thread, .profileHeader: true
    default: false
    }
  }
}
