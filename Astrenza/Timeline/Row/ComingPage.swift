import SwiftUI

/// The planet at the end of a link card whose page is on its way (docs/spec.md, "While something loads"), once that
/// takes a moment. It lies over the plain card, in the room of the button that loads the page on mobile data, so the
/// card is as high with it as without (TL-1).
struct ComingPage: View {
  let isComing: Bool
  @State private var wait = PictureWait()

  var body: some View {
    ZStack {
      Color.clear
      if isComing { LoadingPlanet(size: .small, wait: wait) }
    }
    .allowsHitTesting(false)
    // The card says it.
    .accessibilityHidden(true)
    .onAppear { wait.isOnScreen = true }
    .onDisappear { wait.isOnScreen = false }
  }
}
