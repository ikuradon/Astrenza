import SwiftUI

/// A few words that float over a list: how many posts are unread, what a pull brought. Within a button it is the label,
/// and takes taps around it too (`reachesForTaps`).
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
  /// For the label of a button that floats: it takes taps `Tap.reach` around it, which makes a pill `Tap.usual` high.
  /// The button's margins are smaller by as much, so that it stands where it would.
  public func reachesForTaps() -> some View { padding(Tap.reach).contentShape(.rect) }
}
