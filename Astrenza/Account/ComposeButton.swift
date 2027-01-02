import SwiftUI

/// The button that writes something new, at the bottom right of a list: the glass and the size of the buttons in the
/// top bar, only its symbol in the app's colour (docs/spec.md, "Writing").
struct ComposeButton: View {
  let title: LocalizedStringKey
  let identifier: String
  let action: () -> Void

  /// A button of the top bar, which does not grow with the text either.
  static let size: CGFloat = 44

  init(_ title: LocalizedStringKey = "New post", identifier: String = "list.compose", action: @escaping () -> Void) {
    (self.title, self.identifier, self.action) = (title, identifier, action)
  }

  var body: some View {
    Button(action: action) {
      Image(systemName: "square.and.pencil")
        .font(.system(size: 19, weight: .medium))
        // The symbol's own middle is lower than what the eye takes for it.
        .offset(y: -1)
        .foregroundStyle(.tint)
        .frame(width: Self.size, height: Self.size)
        .contentShape(.circle)
    }
    .buttonStyle(.plain)
    .glassEffect(.regular.interactive(), in: .circle)
    .accessibilityShowsLargeContentViewer { Label(title, systemImage: "square.and.pencil") }
    .accessibilityLabel(Text(title))
    .accessibilityIdentifier(identifier)
  }
}

/// The bottom of a list, over its rows: the button, and beside it, so that it stays where it is, one banner at a time,
/// the remote signer's or `banner`. The list's last row keeps room for both (`TimelineLayoutPolicy.endRowRoom`).
struct ListBottomBar<Banner: View>: View {
  let button: ComposeButton?
  let remote: RemoteSignerModel?
  @ViewBuilder let banner: Banner

  var body: some View {
    HStack(alignment: .bottom, spacing: 12) {
      ZStack(alignment: .bottom) {
        Color.clear.frame(height: 0)
        if let remote, remote.wantsBanner { SignerBanner(remote: remote) } else { banner }
      }
      button
    }
    .padding(.horizontal, 12)
    .padding(.bottom, 8)
  }
}

extension View {
  /// The button for a new post over this list, and what went wrong with it.
  func composesOverList(problem: String?, identifier: String) -> some View {
    modifier(ComposesOverList(problem: problem, identifier: identifier))
  }
}

private struct ComposesOverList: ViewModifier {
  let problem: String?
  let identifier: String
  @Environment(\.accountWriter) private var writer

  func body(content: Content) -> some View {
    content.overlay(alignment: .bottom) {
      ListBottomBar(
        // On a read-only account too, where the writer says what is missing.
        button: writer.map { writer in ComposeButton { writer.compose(at: .newPost) } }, remote: writer?.remote
      ) {
        if let problem {
          BottomBanner(problem, systemImage: "exclamationmark.triangle").lineLimit(2)
            .accessibilityIdentifier("\(identifier).problem")
        } else if let remote = writer?.remote, remote.relayWaits {
          SignerBanner(remote: remote)
        }
      }
      .accessibilityElement(children: .contain)
    }
  }
}
