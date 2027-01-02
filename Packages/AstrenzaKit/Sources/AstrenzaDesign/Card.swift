import SwiftUI

/// Something of its own within a post: a link's preview, a quoted post. Its border, and nothing outside it.
public struct Card<Content: View>: View {
  let content: Content

  public init(@ViewBuilder content: () -> Content) { self.content = content() }

  public var body: some View {
    content.clipShape(.rect(cornerRadius: Corner.card)).cardBorder()
  }
}

extension View {
  /// The border alone, for a card with nothing at its corners to cut: what reaches beyond its lines still draws.
  public func cardBorder() -> some View {
    overlay { RoundedRectangle(cornerRadius: Corner.card).stroke(.border) }
  }
}

/// One of several things beside each other that can be chosen or tapped: a reaction, an emoji of a post.
public struct Chip<Content: View>: View {
  let isOwn: Bool
  let accent: Color?
  let content: Content
  @ScaledMetric(relativeTo: .subheadline) private var height = Tap.chip.side

  /// `isOwn`: the account's own, or the chosen one. `accent`: its colour then, the app's without one.
  public init(isOwn: Bool = false, accent: Color? = nil, @ViewBuilder content: () -> Content) {
    (self.isOwn, self.accent, self.content) = (isOwn, accent, content())
  }

  public var body: some View {
    let own = accent.map { AnyShapeStyle($0) } ?? AnyShapeStyle(.tint)
    content
      .padding(.horizontal, Space.card)
      .frame(minHeight: height)
      .background(isOwn ? AnyShapeStyle(own.opacity(Colours.ownMark)) : AnyShapeStyle(.control), in: .capsule)
      .overlay { if isOwn { Capsule().strokeBorder(own, lineWidth: 1) } }
      .contentShape(.capsule)
  }
}
