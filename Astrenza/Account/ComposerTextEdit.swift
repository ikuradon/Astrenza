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
  /// The new text is selected after it; else the cursor stands behind it.
  fileprivate let staysSelected: Bool

  private init(text: String, range: NSRange, new: String, staysSelected: Bool) {
    (self.text, self.range, self.new, self.staysSelected) = (text, range, new, staysSelected)
  }

  /// Nothing happens unless `text` is written at this moment.
  static func replace(
    _ range: Range<String.Index>, in text: String, with new: String, staysSelected: Bool = false
  ) {
    let edit = ComposerTextEdit(
      text: text, range: NSRange(range, in: text), new: new, staysSelected: staysSelected)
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
    let length = (edit.new as NSString).length
    let behind = NSRange(location: edit.range.location + length, length: 0)
    guard edit.staysSelected else {
      selectedRange = behind
      return
    }
    let selection = NSRange(location: edit.range.location, length: length)
    selectedRange = selection
    // Something puts the cursor behind it a moment later when it is the end of the text (iOS 27.3).
    let changed = text
    Task { [weak self] in
      for _ in 0..<4 {
        do { try await Task.sleep(for: .milliseconds(50)) } catch { return }
        guard let self, self.text == changed else { return }
        if selectedRange == behind { selectedRange = selection }
      }
    }
  }

  @objc fileprivate func meetComposer(_ editor: ComposerEditor) { editor.met(self) }

  /// A text view says that it can paste for a text alone, whatever its paste configuration takes (iOS 27.3). A copied
  /// picture had no "Paste" in the menu over the text, and neither the keyboard's own suggestion nor Command-V brought it.
  /// SwiftUI makes this text view, so that it cannot be of a class of the app's: this one alone gets one, as observing a
  /// value of it does (decision 0014).
  fileprivate func offersPasteOfAnything() {
    let (action, paste) = (#selector(canPerformAction(_:withSender:)), #selector(paste(_:)))
    guard let made: AnyClass = object_getClass(self), made == classForCoder,
      let method = class_getInstanceMethod(made, action)
    else { return }
    let name = "ComposerPaste_" + String(cString: class_getName(made))
    if let known = objc_lookUpClass(name) {
      object_setClass(self, known)
      return
    }
    guard let new: AnyClass = objc_allocateClassPair(made, name, 0) else { return }
    let old = unsafeBitCast(
      method_getImplementation(method), to: (@convention(c) (UITextView, Selector, Selector, Any?) -> Bool).self)
    let can: @convention(block) (UITextView, Selector, Any?) -> Bool = { view, wanted, sender in
      if old(view, action, wanted, sender) { return true }
      guard wanted == paste else { return false }
      return MainActor.assumeIsolated { view.isEditable && (view.pasteDelegate as? ComposerEditor)?.hasCopied == true }
    }
    class_addMethod(new, action, imp_implementationWithBlock(can), method_getTypeEncoding(method))
    objc_registerClassPair(new)
    object_setClass(self, new)
  }
}

/// The text view inside SwiftUI's editor, for what the app has to tell it itself (decisions 0013 and 0014).
@MainActor
final class ComposerEditor: NSObject, UITextPasteDelegate {
  private let clipboard: UIPasteboard
  /// Takes the pictures of a paste, and whether something else was among it.
  private let add: ([ComposerPictures.Pick], Bool) async -> Void
  /// How high the text is; asked for whenever it has another line, also one that is still being converted.
  private let measured: (CGFloat) -> Void
  private var measuring: NSKeyValueObservation?
  private(set) weak var view: UITextView?
  let keyboard = KeyboardHeight()
  /// The things of one paste, which come one by one.
  private var pasted: [@Sendable () async -> [ComposerPictures.Pick]?] = []

  init(
    clipboard: UIPasteboard, add: @escaping ([ComposerPictures.Pick], Bool) async -> Void,
    measured: @escaping (CGFloat) -> Void
  ) {
    (self.clipboard, self.add, self.measured) = (clipboard, add, measured)
  }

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
    if self.view !== view {
      self.view = view
      // Before it is observed, which gives it another class, too.
      view.offersPasteOfAnything()
      measuring = view.observe(\.contentSize, options: [.initial, .new]) { [weak self] _, _ in
        // It changes while the text view is laid out, where nothing else may be changed.
        Task { @MainActor in self?.measure() }
      }
    }
    view.pasteDelegate = self
    // Files and folders of any kind, but no bare "item": that is a picture of the post while it is moved to another place,
    // and it may come over the text.
    view.pasteConfiguration = UIPasteConfiguration(
      acceptableTypeIdentifiers: [UTType.data, .directory].map(\.identifier))
  }

  private func measure() {
    if let view { measured(view.contentSize.height) }
  }

  /// The line being written stays in sight when there is less room: the text view sees to that only while it is typed.
  func showCursor() {
    if let view, view.isFirstResponder { view.scrollRangeToVisible(view.selectedRange) }
  }

  /// Another post of a thread is written from now on. SwiftUI's editor goes on showing the one before while it has the
  /// keyboard, and undoing would bring it back.
  func show(_ text: String) {
    guard let view else { return }
    if view.text != text { view.text = text }
    view.undoManager?.removeAllActions()
  }

  /// Something was copied. This tells no more, and iOS neither asks nor says anything.
  fileprivate var hasCopied: Bool { clipboard.numberOfItems > 0 }

  /// What the system's paste button hands over goes the way of the menu over the text.
  func paste(_ providers: [NSItemProvider]) { view?.paste(itemProviders: providers) }

  /// Every way a paste can take ends here, and something let go over the text, too. A picture becomes one of the post, and
  /// the editor itself takes text alone.
  func textPasteConfigurationSupporting(
    _ textPasteConfigurationSupporting: any UITextPasteConfigurationSupporting, transform item: any UITextPasteItem
  ) {
    let provider = item.itemProvider
    let thing = CopiedThing(provider)
    let words: (@Sendable () async -> String?)? =
      switch thing {
      case .text, .picture(_, hasWords: true): CopiedThing.words(of: provider)
      case .address(let address): { if case .words(let words) = await address.value { words } else { nil } }
      default: nil
      }
    if let words {
      // As a finished text, a plain one too: what the text view loads itself does not always come (iOS 27.3).
      Task { if let words = await words() { item.setResult(string: words) } else { item.setNoResult() } }
    } else {
      item.setNoResult()
    }
    pasted.append(thing.pictures(from: provider))
    guard pasted.count == 1 else { return }
    Task {
      let things = pasted
      pasted = []
      var (pictures, isMore): ([ComposerPictures.Pick], Bool) = ([], false)
      for thing in things {
        if let found = await thing() { pictures += found } else { isMore = true }
      }
      if isMore || !pictures.isEmpty { await add(pictures, isMore) }
    }
  }
}
