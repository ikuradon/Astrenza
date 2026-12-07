import SwiftUI
import TimelineSpikeKit
import UIKit

/// Renders inline `nostr:npub`/`nprofile` mentions as a fixed-size inline image (plan 4.5 a: "when
/// kind 0 arrives, the display name is truncated to the same width, so lines do not rewrap").
///
/// Why an image: an image attachment is one unbreakable glyph with a fixed advance, so the line
/// breaks are identical before and after the name resolves. Equal-width text was not enough: the
/// layout-policy measurements showed CoreText choosing different breaks for equal-width labels
/// (ellipsis, no-break spaces, word joiners). The box is sized from the short npub at the current
/// Dynamic Type size; the resolved name is truncated by measurement to fit inside it.
@MainActor
enum MentionLabelImage {
  struct Rendered {
    let image: UIImage
    let baselineOffset: CGFloat
  }

  private static var cache: [String: Rendered] = [:]

  static func text(for author: SyntheticAuthor, resolved: Bool, size: DynamicTypeSize) -> Text {
    let rendered = render(author: author, resolved: resolved, size: size)
    return Text(Image(uiImage: rendered.image)).baselineOffset(rendered.baselineOffset)
  }

  /// Box size for a mention of `author`; identical for both states by construction.
  static func boxSize(for author: SyntheticAuthor, size: DynamicTypeSize) -> CGSize {
    let font = font(for: size)
    let width = ("@" + author.shortNpub as NSString).size(withAttributes: [.font: font]).width
    return CGSize(width: ceil(width), height: ceil(font.lineHeight))
  }

  static func render(author: SyntheticAuthor, resolved: Bool, size: DynamicTypeSize) -> Rendered {
    // Keyed by what is drawn (the box comes from the short npub, the label from it or the name), not by
    // the author id: two authors with one id (synthetic timelines of different seeds) differ in width.
    let key = "\(author.shortNpub)|\(author.displayName)|\(resolved)|\(size)"
    if let cached = cache[key] { return cached }
    let font = font(for: size)
    let box = boxSize(for: author, size: size)
    let label = resolved ? "@" + author.displayName : "@" + author.shortNpub
    let paragraph = NSMutableParagraphStyle()
    paragraph.lineBreakMode = .byTruncatingTail
    let attributes: [NSAttributedString.Key: Any] = [
      .font: font, .foregroundColor: UIColor.tintColor, .paragraphStyle: paragraph,
    ]
    let image = UIGraphicsImageRenderer(size: box).image { _ in
      (label as NSString).draw(
        with: CGRect(origin: .zero, size: box), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
        attributes: attributes, context: nil)
    }
    // The image sits on the baseline; shift it down by the descender so the drawn text lines up.
    let rendered = Rendered(image: image, baselineOffset: font.descender)
    cache[key] = rendered
    return rendered
  }

  private static func font(for size: DynamicTypeSize) -> UIFont {
    let traits = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(size))
    return UIFont.preferredFont(forTextStyle: .body, compatibleWith: traits)
  }
}
