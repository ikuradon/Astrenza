import HTTPFetch
import HomeTimeline
import SwiftUI
import UIKit

/// Draws NIP-30 custom emoji inline as a fixed-size picture (plan 4.5 a: "Custom emoji render in a fixed box sized to
/// the line height, so the line height does not change when the image loads").
///
/// Why one image of one size in both states: an inline image is one unbreakable glyph with a fixed advance, so the
/// line breaks are the same before and after the picture loads (the same reason as `MentionLabelImage`). The box is a
/// square of the text style's line height at the row's Dynamic Type size; the picture is fitted inside it, whatever
/// its own size.
@MainActor
enum EmojiGlyph {
  struct Rendered {
    let image: UIImage
    let baselineOffset: CGFloat
  }

  /// Keyed by what is drawn: the URL, whether the picture is drawn, the box side and the display scale. Bounded: it is
  /// emptied when it outgrows `capacity` (a cleared glyph is drawn again the same).
  private static var cache: [String: Rendered] = [:]
  static let capacity = 400

  static func text(url: String, picture: DecodedImage?, style: UIFont.TextStyle, size: DynamicTypeSize) -> Text {
    let rendered = render(url: url, picture: picture, style: style, size: size)
    return Text(Image(uiImage: rendered.image)).baselineOffset(rendered.baselineOffset)
  }

  /// The box's side: the style's line height, rounded up to a point.
  static func side(style: UIFont.TextStyle, size: DynamicTypeSize) -> CGFloat {
    ceil(font(style, size).lineHeight)
  }

  static func render(url: String, picture: DecodedImage?, style: UIFont.TextStyle, size: DynamicTypeSize) -> Rendered {
    let font = font(style, size)
    let side = ceil(font.lineHeight)
    let scale = 3.0
    let key = "\(url)|\(picture != nil)|\(side)|\(scale)"
    if let cached = cache[key] { return cached }
    let format = UIGraphicsImageRendererFormat()
    format.scale = scale
    let box = CGRect(x: 0, y: 0, width: side, height: side)
    let image = UIGraphicsImageRenderer(size: box.size, format: format).image { context in
      if let picture {
        let width = CGFloat(picture.pixelWidth)
        let height = CGFloat(picture.pixelHeight)
        let fit = min(side / width, side / height)
        let drawn = CGRect(
          x: (side - width * fit) / 2, y: (side - height * fit) / 2, width: width * fit, height: height * fit)
        // Core Graphics draws bottom-up: flip so the picture is upright.
        context.cgContext.translateBy(x: 0, y: side)
        context.cgContext.scaleBy(x: 1, y: -1)
        context.cgContext.draw(picture.cgImage, in: drawn)
      } else {
        UIColor.systemGray.withAlphaComponent(0.25).setFill()
        UIBezierPath(roundedRect: box.insetBy(dx: side * 0.1, dy: side * 0.1), cornerRadius: side * 0.2).fill()
      }
    }
    // The image sits on the baseline; shift it down by the descender so it spans the line.
    let rendered = Rendered(image: image, baselineOffset: font.descender)
    if cache.count >= capacity { cache.removeAll() }
    cache[key] = rendered
    return rendered
  }

  private static func font(_ style: UIFont.TextStyle, _ size: DynamicTypeSize) -> UIFont {
    let traits = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(size))
    return UIFont.preferredFont(forTextStyle: style, compatibleWith: traits)
  }
}

/// A text with its custom emoji drawn as `EmojiGlyph`s: one `Text`, so it lays out as one paragraph.
@MainActor
enum HomeRichText {
  static func text(
    _ runs: [HomeTextRun], style: UIFont.TextStyle, size: DynamicTypeSize,
    picture: (String) -> DecodedImage?
  ) -> Text {
    let parts = runs.map { run in
      switch run {
      case .text(let text): Text(verbatim: text)
      case .emoji(_, let url): EmojiGlyph.text(url: url, picture: picture(url), style: style, size: size)
      }
    }
    return joined(parts[...])
  }

  /// The parts as one `Text`, joined as a balanced tree. Not one after the other: each join nests the text so far one
  /// level deeper, and SwiftUI resolves the nesting recursively, so a text of a few thousand runs overflowed the
  /// stack.
  static func joined(_ parts: ArraySlice<Text>) -> Text {
    guard parts.count > 1 else { return parts.first ?? Text(verbatim: "") }
    let middle = parts.startIndex + parts.count / 2
    return Text("\(joined(parts[..<middle]))\(joined(parts[middle...]))")
  }
}
