import AstrenzaDesign
import SwiftUI

/// The post's own words for the shown picture, whole: they scroll when they are higher than their share of the screen.
struct ViewerAltText: View {
  let text: String
  let height: CGFloat
  /// A tap on it is one on the picture under it.
  let tapped: () -> Void

  var body: some View {
    AtMost(height: height) {
      ViewThatFits(in: .vertical) {
        // The picture under it takes the finger, and not only on the words: a plate drawn around this would keep it.
        plate(words).allowsHitTesting(false)
        plate(ScrollView { words }.scrollIndicators(.visible))
          .onTapGesture(perform: tapped)
      }
    }
    .accessibilityIdentifier("media.viewer.alt")
  }

  private func plate(_ content: some View) -> some View {
    content
      .background(.overPicture, in: RoundedRectangle(cornerRadius: Corner.panel))
      .clipShape(RoundedRectangle(cornerRadius: Corner.panel))
  }

  private var words: some View {
    Text(verbatim: text).font(.role(.quotedText))
      .padding(.horizontal, 12).padding(.vertical, 8)
      .frame(maxWidth: .infinity, alignment: .leading)
  }
}

/// As high as what is in it, up to `height`: a frame with a greatest height would always take all of it.
private struct AtMost: Layout {
  let height: CGFloat

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    subviews.first?.sizeThatFits(limited(proposal)) ?? .zero
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    subviews.first?.place(at: bounds.origin, proposal: limited(proposal))
  }

  private func limited(_ proposal: ProposedViewSize) -> ProposedViewSize {
    ProposedViewSize(width: proposal.width, height: min(proposal.height ?? height, height))
  }
}
