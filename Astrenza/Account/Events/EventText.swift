import SwiftUI
import UIKit

/// The lines of an event, to select from. A `UITextView` that neither scrolls nor takes a key (decision 0015): of a
/// `Text` only the whole can be selected.
struct EventText: UIViewRepresentable {
  let text: String
  var color = UIColor.label

  func makeUIView(context: Context) -> UITextView {
    let view = UITextView()
    view.isEditable = false
    view.isScrollEnabled = false
    view.backgroundColor = .clear
    view.textContainerInset = .zero
    view.textContainer.lineFragmentPadding = 0
    view.accessibilityIdentifier = "event.json"
    return view
  }

  func updateUIView(_ view: UITextView, context: Context) {
    // An id is 64 letters: larger than this, a line holds a few of them.
    let size = min(context.environment.dynamicTypeSize, .accessibility1)
    let font = UIFontMetrics(forTextStyle: .footnote).scaledFont(
      for: .monospacedSystemFont(ofSize: 12, weight: .regular),
      compatibleWith: UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(size)))
    let paragraph = NSMutableParagraphStyle()
    paragraph.lineBreakMode = .byCharWrapping
    let shown = NSAttributedString(
      string: text, attributes: [.font: font, .foregroundColor: color, .paragraphStyle: paragraph])
    if view.attributedText != shown { view.attributedText = shown }
  }

  func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextView, context: Context) -> CGSize? {
    guard let width = proposal.width, width > 0, width < .infinity else { return nil }
    let size = uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
    return CGSize(width: width, height: size.height.rounded(.up))
  }
}
