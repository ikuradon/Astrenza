import UIKit

/// A change the composer makes to the text being written, carried out by the text view that has the keyboard as if it
/// had been typed (decision 0013): a text that is set from outside moves the cursor to its end, and SwiftUI's editor
/// takes no other place for it. It can be undone, too.
@MainActor
final class ComposerTextEdit: NSObject {
  fileprivate let text: String
  fileprivate let range: NSRange
  fileprivate let new: String

  private init(text: String, range: NSRange, new: String) {
    (self.text, self.range, self.new) = (text, range, new)
  }

  /// Nothing happens unless `text` is written at this moment.
  static func replace(_ range: Range<String.Index>, in text: String, with new: String) {
    let edit = ComposerTextEdit(text: text, range: NSRange(range, in: text), new: new)
    UIApplication.shared.sendAction(#selector(UITextView.carryOutInComposer(_:)), to: nil, from: edit, for: nil)
  }

  /// What the keyboard is still converting stays as it is shown, and the keyboard lets go of it.
  static func endConversion() {
    UIApplication.shared.sendAction(#selector(UITextInput.unmarkText), to: nil, from: nil, for: nil)
  }
}

extension UITextView {
  @objc fileprivate func carryOutInComposer(_ edit: ComposerTextEdit) {
    guard text == edit.text,
      let start = position(from: beginningOfDocument, offset: edit.range.location),
      let end = position(from: start, offset: edit.range.length),
      let range = textRange(from: start, to: end)
    else { return }
    replace(range, withText: edit.new)
    selectedRange = NSRange(location: edit.range.location + (edit.new as NSString).length, length: 0)
  }
}
