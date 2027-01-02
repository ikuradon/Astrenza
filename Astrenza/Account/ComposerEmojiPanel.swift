import AstrenzaDesign
import HomeTimeline
import NostrKit
import Resolvers
import SwiftUI
import TimelineSources
import UIKit

/// The emoji in the keyboard's place (docs/spec.md, "The composer"; decision 0013): the text view shows them instead of
/// the keyboard, so that the writing goes on at its cursor, one emoji after the other.
extension ComposerEditor {
  /// As high as the keyboard was, so that nothing over it moves.
  func showEmoji(for model: ComposerModel, pictures route: PictureRoute?) {
    guard let view, !(view.inputView is ComposerEmojiInput) else { return }
    ComposerTextEdit.endConversion()
    let panel = ComposerEmojiPanel(
      model: model, write: { [weak view] in view?.insertText($0) },
      delete: { [weak view] in if !model.deleteEmoji() { view?.deleteBackward() } },
      close: { [weak self] in self?.showLetters() })
    view.inputView = ComposerEmojiInput(
      panel.environment(\.pictureRoute, route), height: keyboard.height, like: view.traitCollection)
    view.reloadInputViews()
  }

  /// The keyboard comes back where the text has it, and else with the text.
  func showLetters() {
    guard let view, view.inputView is ComposerEmojiInput else { return }
    view.inputView = nil
    if view.isFirstResponder { view.reloadInputViews() }
  }
}

/// How high the keyboard stands on the screen, for what takes its place. With one of keys on the desk there is none, and
/// the panel has a height of its own.
@MainActor
final class KeyboardHeight {
  private(set) var height: CGFloat = 320
  private var watching: Task<Void, Never>?

  init() {
    watching = Task { [weak self] in
      let changes = NotificationCenter.default.notifications(named: UIResponder.keyboardDidChangeFrameNotification)
        .map { ($0.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect)?.height }
      for await height in changes {
        // Less is the bar for the keys on the desk.
        if let height, height > 150 { self?.height = height }
      }
    }
  }

  isolated deinit { watching?.cancel() }
}

/// Where the keyboard would be. It is drawn in a window of the system's, which knows nothing of the look chosen in the
/// app.
private final class ComposerEmojiInput: UIInputView, UIInputViewAudioFeedback {
  private let host: UIHostingController<AnyView>

  init(_ panel: some View, height: CGFloat, like traits: UITraitCollection) {
    host = UIHostingController(rootView: AnyView(panel))
    super.init(frame: CGRect(x: 0, y: 0, width: 0, height: height), inputViewStyle: .keyboard)
    overrideUserInterfaceStyle = traits.userInterfaceStyle
    traitOverrides.preferredContentSizeCategory = traits.preferredContentSizeCategory
    traitOverrides.accent = traits.accent
    tintColor = .appAccent
    host.view.backgroundColor = .clear
    host.view.frame = bounds
    host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    addSubview(host.view)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

  var enableInputClicksWhenVisible: Bool { true }
}

/// The same emoji and the same index as in the sheet, and below them what a text cannot do without.
private struct ComposerEmojiPanel: View {
  let model: ComposerModel
  let write: (String) -> Void
  let delete: () -> Void
  let close: () -> Void
  @State private var board = EmojiBoardModel()
  /// A phone held sideways has no room for two rows under the emoji.
  @State private var isLow = false

  var body: some View {
    let writer = model.writer
    VStack(spacing: 0) {
      EmojiGrid(model: board, emoji: writer.emoji, activity: writer.activity) { emoji in
        UIDevice.current.playInputClick()
        model.insert(emoji)
      }
      .accessibilityIdentifier("composer.panel")
      let layout = isLow ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(VStackLayout(spacing: 0))
      layout {
        EmojiIndex(model: board)
        keys
      }
    }
    .disabled(model.isPosting)
    // As a keyboard, which has one size.
    .grows(to: .tool)
    .onGeometryChange(for: Bool.self) {
      $0.size.width > 500 && $0.size.height < 260
    } action: {
      isLow = $0
    }
  }

  private var keys: some View {
    HStack(spacing: 6) {
      wideKey(
        Text("Keyboard", comment: "The key that brings the keyboard back in place of the emoji"), "keyboard", close
      )
      .accessibilityIdentifier("composer.panel.keyboard")
      key {
        write(" ")
      } label: {
        Text("Space", comment: "The space key of a keyboard")
          .lineLimit(1)
          .frame(maxWidth: .infinity, minHeight: 44)
          .background(.control, in: .rect(cornerRadius: Corner.card))
      }
      .frame(width: isLow ? 88 : nil)
      .accessibilityIdentifier("composer.panel.space")
      wideKey(
        Text("Delete", comment: "The key that deletes the character before the cursor"), "delete.backward", delete
      )
      .buttonRepeatBehavior(.enabled)
      .accessibilityIdentifier("composer.panel.delete")
      wideKey(Text("New line", comment: "The return key of a keyboard"), "return") { write("\n") }
        .accessibilityIdentifier("composer.panel.return")
    }
    .padding(.horizontal, 8)
    .padding(.vertical, 6)
  }

  private func wideKey(_ title: Text, _ symbol: String, _ action: @escaping () -> Void) -> some View {
    key(action: action) {
      Image(systemName: symbol)
        .frame(width: 56, height: 44)
        .background(.control, in: .rect(cornerRadius: Corner.card))
    }
    .accessibilityLabel(title)
  }

  /// Sounds as one of the keyboard's, when those do.
  private func key(action: @escaping () -> Void, @ViewBuilder label: () -> some View) -> some View {
    Button {
      UIDevice.current.playInputClick()
      ButtonKind.quiet.feel()
      action()
    } label: {
      label().contentShape(.rect)
    }
    .buttonStyle(EmojiKeyStyle())
  }
}

private struct EmojiKeyStyle: ButtonStyle {
  func makeBody(configuration: Configuration) -> some View {
    configuration.label.opacity(configuration.isPressed ? ButtonKind.pressed : 1)
  }
}
