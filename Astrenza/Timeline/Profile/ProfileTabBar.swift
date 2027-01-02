import AstrenzaDesign
import SwiftUI
import TimelineSources

/// The profile's lists by name, below its header. With a text so large that they do not fit beside each other they stand
/// in two lines, or in four: a name is never cut nor made smaller, and nothing in the list scrolls sideways, which would
/// take drags from it. Every name has the room it needs while its list shows, so the bar keeps its height and the names
/// their places when another one is chosen.
struct ProfileTabBar: View {
  let shown: ProfileListTab
  /// Of one line.
  let height: CGFloat
  @Environment(\.timelineRowActions) private var actions

  var body: some View {
    ViewThatFits(in: .horizontal) {
      lines(of: 4)
      lines(of: 2)
      lines(of: 1)
    }
  }

  private func lines(of count: Int) -> some View {
    let tabs = ProfileListTab.allCases
    return VStack(spacing: 0) {
      ForEach(Array(stride(from: 0, to: tabs.count, by: count)), id: \.self) { start in
        line(tabs[start..<min(start + count, tabs.count)]).frame(height: height)
      }
    }
  }

  private func line(_ tabs: ArraySlice<ProfileListTab>) -> some View {
    SharedRest {
      ForEach(tabs, id: \.self) { tab in
        Button {
          actions.perform(.showTab(tab))
        } label: {
          Text(tab.title)
            .font(.role(.control))
            .hidden()
            .overlay {
              Text(tab.title)
                .font(.subheadline.weight(tab == shown ? .semibold : .regular))
                .foregroundStyle(tab == shown ? Color.primary : .textSecondary)
            }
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

/// A row whose parts are equally wide where that is enough for each, and else have the width they ask for and share what
/// is left. An `HStack` would cut the longest name while the others have room.
private struct SharedRest: Layout {
  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Void) -> CGSize {
    let asked = subviews.map { $0.sizeThatFits(.unspecified) }
    let width = asked.map(\.width).reduce(0, +)
    return CGSize(width: max(width, proposal.width ?? 0), height: proposal.height ?? asked.map(\.height).max() ?? 0)
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Void) {
    let widths = subviews.map { $0.sizeThatFits(.unspecified).width }
    guard !widths.isEmpty else { return }
    let equal = bounds.width / CGFloat(widths.count)
    let rest = max(0, bounds.width - widths.reduce(0, +)) / CGFloat(widths.count)
    var x = bounds.minX
    for (subview, asked) in zip(subviews, widths) {
      let width = (widths.max() ?? 0) <= equal ? equal : asked + rest
      subview.place(at: CGPoint(x: x, y: bounds.minY), proposal: ProposedViewSize(width: width, height: bounds.height))
      x += width
    }
  }
}
