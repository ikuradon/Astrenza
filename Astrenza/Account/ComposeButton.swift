import AstrenzaDesign
import SwiftUI

/// The button that writes something new, over a list: a white pencil on the app's deeper colour (docs/spec.md, "The
/// compose button").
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
    Button(action: action) { ComposeSign() }
      .buttonStyle(.main(.floating))
      .accessibilityShowsLargeContentViewer { Label(title, systemImage: ComposeSign.symbol) }
      .accessibilityLabel(Text(title))
      .accessibilityIdentifier(identifier)
  }
}

extension ComposeButton {
  /// For a new post of the account, on a read-only one too, where the writer says what is missing. Nil while the button
  /// stands in the tab bar.
  init?(writing writer: AccountWriter, identifier: String = "list.compose") {
    guard !AppPreferences.shared.composePlace.isInBar else { return nil }
    self.init(identifier: identifier) { writer.compose(at: .newPost) }
  }
}

struct ComposeSign: View {
  static let symbol = "square.and.pencil"

  var body: some View {
    // The symbol's own middle is lower than what the eye takes for it.
    Image(systemName: Self.symbol).offset(y: -1)
  }
}

/// What lies over a list between the bars: the button at the spot the user chose, and at the bottom one banner at a
/// time, the writer's (`WriterBanner`) or `banner`, which makes room for the button (`BesideButton`). The list's last row
/// keeps room for both (`TimelineLayoutPolicy.endRowRoom`).
struct ListBottomBar<BannerView: View>: View {
  let button: ComposeButton?
  let writer: AccountWriter?
  @ViewBuilder let banner: BannerView

  var body: some View {
    BesideButton(spot: AppPreferences.shared.composePlace.spot) {
      ZStack(alignment: .bottom) {
        Color.clear.frame(height: 0)
        if let writer, writer.wantsBanner { WriterBanner(writer: writer) } else { banner }
      }
      // So that what the list is called does not go over to them. Each by itself: a group of both would lie over the
      // whole list.
      .accessibilityElement(children: .contain)
      button
    }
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
    content.overlay {
      ListBottomBar(button: writer.flatMap { ComposeButton(writing: $0) }, writer: writer) {
        if let problem {
          Banner(problem, systemImage: "exclamationmark.triangle")
            .accessibilityIdentifier("\(identifier).problem")
        } else if let remote = writer?.remote, remote.relayWaits {
          SignerBanner(remote: remote)
        }
      }
    }
  }
}
