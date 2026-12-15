import ResolverCore

/// What a home row's height depends on beyond what the row is first shown with (decision 0002, "Content-sized rows"):
/// rows size to their content, so a resolve that changes this value changes the row's height, and the timeline declares
/// that change in the batch that applies it (measured and compensated there, held during a momentum). A resolve that
/// leaves it equal draws inside the sizes the row already has. Today only the link card sizes to what resolves; the
/// media boxes, the quote card and the repost card keep fixed sizes.
public struct HomeRowLayout: Hashable, Sendable {
  /// The link card, when the row draws one.
  public var link: HomeLinkCardLayout?
}

/// The form of a link card, and what in it sizes the card.
public enum HomeLinkCardLayout: Hashable, Sendable {
  /// The host and the URL, one line each: before the page is read, when it cannot be read or names nothing (or only a
  /// picture the loader refuses), and in mobile data mode before a tap. One height for a given Dynamic Type size and
  /// width.
  case plain
  /// The host, the title (two lines at most) and the description (two lines at most), without a picture.
  case compact(title: String?, description: String?)
  /// The picture on top at `aspect` (hundredths of width / height), then the host, title and description.
  case large(aspect: Int, title: String?, description: String?)

  /// The aspect of a picture whose size is not known yet (hundredths): the shape most pages give their picture.
  public static let defaultAspect = 191
  /// The aspects a large card's picture takes (hundredths): a wider picture is cropped to the widest, a taller one to
  /// the tallest, whose height at the text column's width is near 0.7 of the screen's width (the column is about 0.8
  /// of it).
  public static let aspects = 114...300

  /// `size`'s aspect in hundredths, within `aspects`: rounded, so the same picture always gives the same card.
  public static func aspect(of size: PictureSize) -> Int {
    let hundredths = (Double(size.width) * 100 / Double(size.height)).rounded()
    return Int(min(max(hundredths, Double(aspects.lowerBound)), Double(aspects.upperBound)))
  }
}

extension HomePost {
  /// The row's layout (`HomeRowLayout`). `loadable` says whether a picture URL may be asked for at all: a picture
  /// that may not gives the card no picture.
  public func rowLayout(loadable: (String) -> Bool) -> HomeRowLayout {
    HomeRowLayout(link: linkCardLayout(loadable: loadable))
  }

  /// The link card's form: none under a content warning's cover or in a repost (neither draws the card).
  func linkCardLayout(loadable: (String) -> Bool) -> HomeLinkCardLayout? {
    guard link != nil, contentWarning == nil else { return nil }
    if case .repost = body { return nil }
    guard resolved.linkRead, let preview = resolved.linkPreview else { return .plain }
    guard let image = preview.image, loadable(image) else {
      // A page that names only a picture the loader refuses has nothing for the card to show but its URL.
      guard preview.title != nil || preview.description != nil else { return .plain }
      return .compact(title: preview.title, description: preview.description)
    }
    let size = preview.imageSize ?? resolved.linkPictureSize
    let aspect = size.map(HomeLinkCardLayout.aspect) ?? HomeLinkCardLayout.defaultAspect
    return .large(aspect: aspect, title: preview.title, description: preview.description)
  }
}
