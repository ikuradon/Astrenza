import SwiftUI

/// "Protect this post" (docs/spec.md, "Protected posts"): off at each new post, and kept with the draft.
extension ComposerModel {
  var isProtected: Bool {
    get { draft.isProtected }
    set { draft.isProtected = newValue }
  }
}

/// In the menu, with what it means below its name: whom the post is for may never see it.
struct ComposerProtectionSwitch: View {
  @Bindable var model: ComposerModel

  var body: some View {
    Toggle(isOn: $model.isProtected) {
      Label("Protect this post", systemImage: ProtectedMark.symbol)
      Text("Only on your own relays. People you answer or name see it only there.")
    }
    .disabled(!model.isOpen || model.isPosting)
    .accessibilityIdentifier("composer.protect")
  }
}

/// While it is on, as the menu that says so is closed. A new post says as much as a reply from the start: a line that
/// comes with the first name would move what is written.
struct ComposerProtectedNote: View {
  let model: ComposerModel
  /// One line has to do.
  let isShort: Bool

  var body: some View {
    if model.isProtected {
      Label {
        if isShort {
          Text("Protected: sent to your own relays only.").lineLimit(1).minimumScaleFactor(0.7)
        } else {
          Text(
            """
            Protected: sent to your own relays only. Whoever you answer, name or quote sees it only if they read there.
            """)
        }
      } icon: {
        Image(systemName: ProtectedMark.symbol)
      }
      .labelIconToTitleSpacing(6)
      .font(.footnote)
      .foregroundStyle(.secondary)
      .padding(.bottom, 6)
      // As the note of a signer below it.
      .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
      .accessibilityElement(children: .combine)
      .accessibilityIdentifier("composer.protected")
    }
  }
}
