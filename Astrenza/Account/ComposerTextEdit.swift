import UIKit
import UniformTypeIdentifiers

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

  @objc fileprivate func meetComposer(_ editor: ComposerEditor) { editor.met(self) }
}

/// The text view inside SwiftUI's editor, for what the app has to tell it itself (decisions 0013 and 0014).
@MainActor
final class ComposerEditor: NSObject, UITextPasteDelegate {
  private let add: ([ComposerPictures.Pick]) async -> Void
  private weak var view: UITextView?
  /// The pictures of one paste, which come one by one.
  private var pasted: [ComposerPictures.Pick] = []

  init(add: @escaping ([ComposerPictures.Pick]) async -> Void) { self.add = add }

  /// Finds the text view that has the keyboard, or will in a moment.
  func attach() async {
    for _ in 0..<20 {
      let isMet = UIApplication.shared.sendAction(
        #selector(UITextView.meetComposer(_:)), to: nil, from: self, for: nil)
      if isMet { return }
      do { try await Task.sleep(for: .milliseconds(50)) } catch { return }
    }
  }

  fileprivate func met(_ view: UITextView) {
    self.view = view
    view.pasteDelegate = self
    let configuration = UIPasteConfiguration(forAccepting: NSString.self)
    configuration.addAcceptableTypeIdentifiers([UTType.image.identifier])
    view.pasteConfiguration = configuration
  }

  /// Another post of a thread is written from now on. SwiftUI's editor goes on showing the one before while it has the
  /// keyboard, and undoing would bring it back.
  func show(_ text: String) {
    guard let view else { return }
    if view.text != text { view.text = text }
    view.undoManager?.removeAllActions()
  }

  /// A picture becomes one of the post; the editor itself takes text alone.
  func textPasteConfigurationSupporting(
    _ textPasteConfigurationSupporting: any UITextPasteConfigurationSupporting, transform item: any UITextPasteItem
  ) {
    let provider = item.itemProvider
    guard provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) else { return item.setDefaultResult() }
    item.setNoResult()
    pasted.append(ComposerPictureSource.pasted(provider))
    guard pasted.count == 1 else { return }
    Task {
      let all = pasted
      pasted = []
      await add(all)
    }
  }
}
