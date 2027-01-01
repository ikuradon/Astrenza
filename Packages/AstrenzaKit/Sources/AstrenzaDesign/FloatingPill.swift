import SwiftUI

/// A few words that float over a list: how many posts are unread, what a pull brought. Within a button it is the label,
/// and the button's place for taps is larger than the pill (`reachesForTaps`).
public struct FloatingPill<Content: View>: View {
  let content: Content

  public init(@ViewBuilder content: () -> Content) { self.content = content() }

  public var body: some View {
    content
      .font(.role(.detailStrong))
      .padding(Space.pill)
      .background(.regularMaterial, in: .rect(cornerRadius: Corner.bubble))
      .shadow(color: .black.opacity(0.15), radius: 4, y: 2)
  }
}

extension View {
  /// For the label of a button that floats: it takes taps up to `Tap.usual` around it, and stands where it stood.
  public func reachesForTaps() -> some View {
    padding(.horizontal, Space.usual)
      .frame(minHeight: Tap.usual.side)
      .contentShape(.rect)
      .padding(.horizontal, -Space.usual)
  }
}
