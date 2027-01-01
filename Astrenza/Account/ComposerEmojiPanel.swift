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

/// Where the keyboard would be. It is drawn in a window of the system's, which knows neither the look nor the text size
/// chosen in the app.
private final class ComposerEmojiInput: UIInputView, UIInputViewAudioFeedback {
  private let host: UIHostingController<AnyView>

  init(_ panel: some View, height: CGFloat, like traits: UITraitCollection) {
    host = UIHostingController(rootView: AnyView(panel))
    super.init(frame: CGRect(x: 0, y: 0, width: 0, height: height), inputViewStyle: .keyboard)
    overrideUserInterfaceStyle = traits.userInterfaceStyle
    traitOverrides.preferredContentSizeCategory = traits.preferredContentSizeCategory
    host.view.backgroundColor = .clear
    host.view.frame = bounds
    host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    addSubview(host.view)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

  var enableInputClicksWhenVisible: Bool { true }
}

/// The emoji used last, the account's own in their sets and common ones, and below them what a text cannot do without.
private struct ComposerEmojiPanel: View {
  let model: ComposerModel
  let write: (String) -> Void
  let delete: () -> Void
  let close: () -> Void
  /// Of the account that posts. What is tapped here must not move the others.
  @State private var last: [ReactionEmoji] = []
  @State private var pictures = AccountPictures()
  @Environment(\.pictureRoute) private var route

  var body: some View {
    VStack(spacing: 0) {
      ScrollView {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 44), spacing: 0)], alignment: .leading, spacing: 2) {
          shelf(Text("Last used"), last)
          ForEach(model.writer.emoji.lists.sections) { section in
            shelf(section.title.map { Text(verbatim: $0) } ?? Text("Your emoji"), section.emoji)
          }
          shelf(Text("Common"), EmojiNames.common)
        }
        .padding(.horizontal, 8)
        .padding(.bottom, 8)
      }
      .accessibilityIdentifier("composer.panel")
      keys
    }
    // As a keyboard, which has one size.
    .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    .task(id: model.writer.account) {
      last = model.writer.activity.lastEmoji(16)
      await model.writer.emoji.open()
    }
  }

  @ViewBuilder private func shelf(_ title: Text, _ emoji: [ReactionEmoji]) -> some View {
    if !emoji.isEmpty {
      Section {
        ForEach(emoji) { emoji in
          key {
            model.insert(emoji)
          } label: {
            ReactionGlyph(emoji: emoji, picturesReady: pictures.ready, pictures: pictures, isLarge: true)
              .lineLimit(1)
              .frame(maxWidth: .infinity, minHeight: 44)
          }
          .accessibilityLabel(emoji.spoken)
          .accessibilityIdentifier("composer.panel.emoji")
          .task(id: emoji) { load(emoji) }
        }
      } header: {
        title
          .font(.footnote.weight(.semibold))
          .foregroundStyle(.secondary)
          .lineLimit(1)
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(.leading, 8)
          .padding(.top, 10)
          .accessibilityAddTraits(.isHeader)
      }
    }
  }

  private func load(_ emoji: ReactionEmoji) {
    guard let picture = emoji.custom?.imageURL else { return }
    pictures.load([picture], as: .emoji, by: route, mayDownload: !ResolverDisplay.shared.picturesWait)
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
          .background(Color(.tertiarySystemFill), in: .rect(cornerRadius: 8))
      }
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
        .background(Color(.tertiarySystemFill), in: .rect(cornerRadius: 8))
    }
    .accessibilityLabel(title)
  }

  /// Sounds as one of the keyboard's, when those do.
  private func key(action: @escaping () -> Void, @ViewBuilder label: () -> some View) -> some View {
    Button {
      UIDevice.current.playInputClick()
      action()
    } label: {
      label().contentShape(.rect)
    }
    .buttonStyle(EmojiKeyStyle())
    .disabled(model.isPosting)
  }
}

private struct EmojiKeyStyle: ButtonStyle {
  func makeBody(configuration: Configuration) -> some View {
    configuration.label.opacity(configuration.isPressed ? 0.4 : 1)
  }
}
