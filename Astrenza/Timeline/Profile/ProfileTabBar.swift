import SwiftUI
import TimelineSources

/// The profile's lists by name, below its header. Each takes the room its name needs and an equal part of the rest. With
/// a text so large that they do not all fit, the bar scrolls sideways: a name is never cut nor made smaller.
struct ProfileTabBar: View {
  let shown: ProfileListTab
  @Environment(\.timelineRowActions) private var actions

  var body: some View {
    ViewThatFits(in: .horizontal) {
      tabs
      ScrollViewReader { bar in
        ScrollView(.horizontal) { tabs }
          .scrollIndicators(.hidden)
          .onAppear { bar.scrollTo(shown, anchor: .center) }
          .onChange(of: shown) { bar.scrollTo(shown, anchor: .center) }
      }
    }
  }

  private var tabs: some View {
    SharedRest {
      ForEach(ProfileListTab.allCases, id: \.self) { tab in
        Button {
          actions.perform(.showTab(tab))
        } label: {
          Text(tab.title)
            .font(.subheadline.weight(tab == shown ? .semibold : .regular))
            .foregroundStyle(tab == shown ? .primary : .secondary)
            .lineLimit(1)
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay(alignment: .bottom) {
              Rectangle().fill(tab == shown ? Color.accentColor : .clear).frame(height: 2)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("profile.tab.\(tab.rawValue)")
        .accessibilityAddTraits(tab == shown ? .isSelected : [])
      }
    }
  }
}

/// A row whose parts have the width they ask for and share what is left equally. An `HStack` would give all of them the
/// same width, and cut the longest name while the others have room.
private struct SharedRest: Layout {
  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Void) -> CGSize {
    let asked = subviews.map { $0.sizeThatFits(.unspecified) }
    let width = asked.map(\.width).reduce(0, +)
    return CGSize(width: max(width, proposal.width ?? 0), height: proposal.height ?? asked.map(\.height).max() ?? 0)
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Void) {
    let widths = subviews.map { $0.sizeThatFits(.unspecified).width }
    guard !widths.isEmpty else { return }
    let rest = max(0, bounds.width - widths.reduce(0, +)) / CGFloat(widths.count)
    var x = bounds.minX
    for (subview, width) in zip(subviews, widths) {
      subview.place(
        at: CGPoint(x: x, y: bounds.minY), proposal: ProposedViewSize(width: width + rest, height: bounds.height))
      x += width + rest
    }
  }
}
