import SwiftUI

/// What went wrong, in a bar over the bottom of a screen: an overlay, so it moves nothing under it.
struct BottomBanner: View {
  let text: String
  let systemImage: String

  init(_ text: String, systemImage: String) {
    self.text = text
    self.systemImage = systemImage
  }

  var body: some View {
    Label(text, systemImage: systemImage)
      .font(.callout)
      .bottomBannerStyle()
  }
}

extension View {
  func bottomBannerStyle() -> some View {
    padding(.horizontal, 14)
      .padding(.vertical, 10)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(.thickMaterial, in: .rect(cornerRadius: 12))
  }
}
