import AstrenzaDesign
import SwiftUI

/// What comes of copying, saving or sharing a picture (`PictureKeeper`): a small plate over the list or the full screen,
/// which moves nothing under it.
struct PictureSign: View {
  private let keeper = PictureKeeper.shared

  var body: some View {
    ZStack {
      switch keeper.state {
      case .loading(let share): loading(share)
      case .copied: Label("Copied", systemImage: "checkmark").plate().transition(.opacity)
      case .saved: Label("Saved to Photos", systemImage: "checkmark").plate().transition(.opacity)
      case .failed(let problem, let address):
        HStack(alignment: .top, spacing: 4) {
          OriginalProblemView(problem: problem, address: address) { keeper.close() }
          close("Close")
        }
        .plate().transition(.opacity)
      case nil: EmptyView()
      }
    }
    .font(.role(.banner))
    .foregroundStyle(.primary)
    .padding(.horizontal, 16)
    // Above the tabs, and above the buttons of the full screen.
    .padding(.bottom, 72)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
    .animation(Motion.answer.animation, value: keeper.state)
  }

  private func loading(_ share: LoadingShare?) -> some View {
    HStack(spacing: 4) {
      HStack(spacing: 8) {
        LoadingPlanet(size: .small, share: share).accessibilityHidden(true)
        Text("Loading the original")
      }
      .accessibilityElement(children: .combine)
      .accessibilityValue(share)
      close("Cancel")
    }
    .plate().transition(.opacity)
    .accessibilityIdentifier("picture.loading")
  }

  private func close(_ title: LocalizedStringKey) -> some View {
    BannerCloseButton(Text(title), identifier: "picture.close") { keeper.close() }
  }
}

/// Why the original is not there, with what helps: the browser may have what it takes.
struct OriginalProblemView: View {
  let problem: OriginalProblem
  let address: String
  /// Something was opened.
  var left: () -> Void = {}
  @Environment(\.openURL) private var openURL

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text(verbatim: problem.words)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityIdentifier("picture.problem")
      switch problem {
      case .notAllowed:
        button("Open Settings", URL(string: UIApplication.openSettingsURLString))
      case .notLoaded, .tooLarge, .notSaved:
        button("Open in browser", TextLink.page(at: address))
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  @ViewBuilder private func button(_ title: LocalizedStringKey, _ url: URL?) -> some View {
    if let url {
      Button(title) {
        left()
        openURL(url)
      }
      .buttonStyle(.quiet(.capsule))
      .accessibilityIdentifier("picture.open")
    }
  }
}
