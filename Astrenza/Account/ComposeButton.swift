import AstrenzaDesign
import SwiftUI

/// The button that writes something new, at the bottom right of a list: a white pencil on the app's deeper colour
/// (docs/spec.md, "Writing").
struct ComposeButton: View {
  let title: LocalizedStringKey
  let identifier: String
  let action: () -> Void

  /// It does not grow with the text, as the buttons of the top bar do not.
  nonisolated static let size = ButtonSize.floating

  init(_ title: LocalizedStringKey = "New post", identifier: String = "list.compose", action: @escaping () -> Void) {
    (self.title, self.identifier, self.action) = (title, identifier, action)
  }

  var body: some View {
    Button(action: action) {
      // The symbol's own middle is lower than what the eye takes for it.
      Image(systemName: "square.and.pencil").offset(y: -1)
    }
    .buttonStyle(.main(.floating))
    .accessibilityShowsLargeContentViewer { Label(title, systemImage: "square.and.pencil") }
    .accessibilityLabel(Text(title))
    .accessibilityIdentifier(identifier)
  }
}

/// The bottom of a list, over its rows: the button, and beside it, so that it stays where it is, one banner at a time,
/// the writer's (`WriterBanner`) or `banner`. The list's last row keeps room for both (`TimelineLayoutPolicy.endRowRoom`).
struct ListBottomBar<BannerView: View>: View {
  let button: ComposeButton?
  let writer: AccountWriter?
  @ViewBuilder let banner: BannerView

  var body: some View {
    HStack(alignment: .bottom, spacing: 12) {
      ZStack(alignment: .bottom) {
        Color.clear.frame(height: 0)
        if let writer, writer.wantsBanner { WriterBanner(writer: writer) } else { banner }
      }
      button
    }
    .overPage()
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
        button: writer.map { writer in ComposeButton { writer.compose(at: .newPost) } }, writer: writer
      ) {
        if let problem {
          Banner(problem, systemImage: "exclamationmark.triangle")
            .accessibilityIdentifier("\(identifier).problem")
        } else if let remote = writer?.remote, remote.relayWaits {
          SignerBanner(remote: remote)
        }
      }
      .accessibilityElement(children: .contain)
    }
  }
}
