import ResolverCore

/// What sizes a post's media (decision 0002, "Content-sized rows"): the part of `HomeRowLayout` the media boxes add.
/// Only what changes the boxes' height is in it; the split of a grid's frame, the badges and the "+N" tile are drawn
/// from the post and never size anything.
public enum HomeMediaLayout: Hashable, Sendable {
  /// One box at `aspect` (hundredths of its width over its height, within `imageAspects` for a picture and
  /// `videoAspects` for a video). A picture's aspect comes from its `imeta dim`, else from the size its loaded picture
  /// had (`HomeResolved.mediaSize`), else `capAspect`; a video's from its `dim`, else `defaultVideoAspect`.
  case single(aspect: Int)
  /// A grid of `count` tiles (two to four: a fifth item and later ones are counted on the fourth tile) in a frame 16:9
  /// at the column's width; or, for two pictures whose `dim` shows both landscape, two rows at the column's width whose
  /// heights add up to `stacked` hundredths of it (at most `stackedCap`), with the tiles' gap between them, the frame at
  /// most the cap height. Known from the event, so it never changes.
  case grid(count: Int, stacked: Int?)

  /// A single picture's aspects: a wider one is centre-cropped to the widest, a taller one to the tallest.
  public static let imageAspects = 57...300
  /// The aspect at which a single picture reaches the cap height (the column's width / 1.14, near 0.7 of the screen's
  /// width): a wider picture takes the column's width, a taller one the cap height and a narrower box. Also the box of
  /// a picture whose size is not known.
  public static let capAspect = 114
  /// A single video's aspects (its box never learns: no picture of it is loaded).
  public static let videoAspects = 75...300
  /// A video without `dim`: 16:9.
  public static let defaultVideoAspect = 178
  /// The tiles a grid shows.
  public static let shownTiles = 4
  /// The stacked pair's height at most, in hundredths of the column's width: the single picture's cap.
  public static let stackedCap = 88

  /// `size`'s aspect in hundredths, rounded, so the same picture always gives the same box; not clamped.
  public static func aspect(of size: PictureSize) -> Int {
    Int((Double(size.width) * 100 / Double(size.height)).rounded())
  }

  /// Longer than any box of a list: alone in its post it still loses more than a twentieth. By the picture alone, not by
  /// what its box cuts now: a box that still learns its size cuts pictures it will show whole.
  public static func isLong(_ size: PictureSize) -> Bool {
    let aspect = Double(size.width) * 100 / Double(size.height)
    return aspect < Double(imageAspects.lowerBound) * 0.95 || aspect * 0.95 > Double(imageAspects.upperBound)
  }

  /// The box of a single picture of `size` (`nil`: not known).
  public static func picture(_ size: PictureSize?) -> Int {
    guard let size else { return capAspect }
    return min(max(aspect(of: size), imageAspects.lowerBound), imageAspects.upperBound)
  }

  /// The box of a single video of `size` (`nil`: no `dim`).
  public static func video(_ size: PictureSize?) -> Int {
    guard let size else { return defaultVideoAspect }
    return min(max(aspect(of: size), videoAspects.lowerBound), videoAspects.upperBound)
  }

  /// The stacked pair's rows in hundredths of the column's width: two items whose `dim` shows both landscape, each as
  /// tall as the column's width over its aspect clamped to `imageAspects` (so between a third and the whole of the
  /// width: a wider picture is centre-cropped, as a single one is); `nil` otherwise (side by side).
  public static func stackedRows(_ media: [HomeMedia]) -> [Double]? {
    guard media.count == 2, media.allSatisfy(\.isLandscape) else { return nil }
    let rows = media.compactMap(\.size).map { 10_000 / Double(picture($0)) }
    return rows.count == 2 ? rows : nil
  }

  /// The stacked pair's rows together in hundredths of the column's width, at most `stackedCap`: between 67 and the
  /// cap, never zero, whatever `dim` says (`stackedRows`). The frame adds the gap between the rows and stays within the
  /// cap height.
  public static func stacked(_ media: [HomeMedia]) -> Int? {
    stackedRows(media).map { min(Int($0.reduce(0, +).rounded()), stackedCap) }
  }
}

extension HomeMedia {
  /// Both sides of its `imeta dim`, when it gives them within `PictureSize.sides`.
  public var size: PictureSize? {
    guard let width, let height else { return nil }
    return PictureSize(width: width, height: height)
  }

  /// Its `dim` shows it wider than tall.
  public var isLandscape: Bool { size.map { $0.width > $0.height } ?? false }
}

extension HomePost {
  /// The media's layout: none without media, under a content warning's cover (it draws only the cover) or in a repost.
  public var mediaLayout: HomeMediaLayout? {
    isCovered ? nil : drawnMediaLayout
  }

  /// The media's layout once drawn: also under a content warning, which a quote card's reveal uncovers.
  public var drawnMediaLayout: HomeMediaLayout? {
    guard case .media(let media) = body, let first = media.first else { return nil }
    guard media.count == 1 else {
      return .grid(count: min(media.count, HomeMediaLayout.shownTiles), stacked: HomeMediaLayout.stacked(media))
    }
    if first.isVideo { return .single(aspect: HomeMediaLayout.video(first.size)) }
    return .single(aspect: HomeMediaLayout.picture(first.size ?? resolved.mediaSize))
  }

  /// The URL of a single picture whose event states no size (no usable `imeta dim`): its box sizes to the picture's
  /// size once it loaded (`HomeResolved.mediaSize`). `nil` for a video, a grid, or a picture with `dim`.
  public var learningMediaURL: String? {
    guard case .media(let media) = body, media.count == 1, let first = media.first, !first.isVideo, first.size == nil
    else { return nil }
    return first.url
  }

  /// The single picture's size as its event states it or as it loaded; `nil` for a video, a grid, or before either.
  public var singlePictureSize: PictureSize? {
    guard case .media(let media) = body, media.count == 1, let first = media.first, !first.isVideo else { return nil }
    return first.size ?? resolved.mediaSize
  }
}
