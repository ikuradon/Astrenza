import AstrenzaDesign
import SwiftUI

/// Where the button for a new post stands: once for all lists and accounts (docs/spec.md, "The compose button").
struct ComposePlace: Equatable {
  typealias Tab = AccountTabsModel.Tab

  /// In the tab bar; else it floats over the lists.
  var isInBar = false
  /// Where it floats. The one of Messages does so in any case.
  var spot = ComposeSpot()
  var slot = Slot.middle
  /// The tab whose place it has in the bar.
  var replaced = Tab.profile

  enum Slot: String, CaseIterable {
    case left, middle, right
  }

  /// Every tab but Home, which has the menu that leads to the one that made room.
  static let replaceable = TabOrder.standard.filter { $0 != .home }

  /// The tab that is not in the bar.
  var missing: Tab? { isInBar ? replaced : nil }
}

/// What the tab bar holds.
enum BarPlace: Hashable {
  case tab(AccountTabsModel.Tab)
  case compose
}

extension TabOrder {
  /// From the left to the right, in the user's order.
  static func bar(_ tabs: [Tab], _ place: ComposePlace) -> [BarPlace] {
    guard place.isInBar else { return tabs.map(BarPlace.tab) }
    var bar = tabs.filter { $0 != place.replaced }.map(BarPlace.tab)
    let index =
      switch place.slot {
      case .left: 0
      case .middle: bar.count / 2
      case .right: bar.count
      }
    bar.insert(.compose, at: index)
    return bar
  }
}

/// Where the button floats: at an edge, for in the middle it would cover the posts, and at a share of the height between
/// the bars, so that it is never under one of them, whatever the phone and however high they are.
struct ComposeSpot: Equatable {
  enum Edge: String {
    case left, right

    var other: Edge { self == .left ? .right : .left }
  }

  var edge = Edge.right
  /// 0 is right below the top bar, 1 right above the tab bar.
  var height = 1.0 { didSet { height = Self.share(height) } }

  init(edge: Edge = .right, height: Double = 1) { (self.edge, self.height) = (edge, Self.share(height)) }

  /// The one next to where a finger left the button with its middle at `middle`.
  init(nearest middle: CGPoint, in page: CGSize) {
    let way = Self.way(in: page)
    let down = middle.y - ComposeButton.size / 2 - Self.margin.bottom
    self.init(edge: middle.x < page.width / 2 ? .left : .right, height: way > 0 ? down / way : 1)
  }

  /// `page`: the room between the bars.
  func frame(in page: CGSize) -> CGRect {
    let side = ComposeButton.size
    return CGRect(
      x: edge == .left ? Self.margin.leading : page.width - Self.margin.trailing - side,
      y: Self.margin.bottom + Self.way(in: page) * height, width: side, height: side)
  }

  /// As far from the bars as from the edges of the screen a banner is.
  private static let margin = Space.overlay

  /// How far down it can go.
  private static func way(in page: CGSize) -> CGFloat {
    max(page.height - ComposeButton.size - 2 * margin.bottom, 0)
  }

  /// A stored number may be anything.
  private static func share(_ height: Double) -> Double { height.isFinite ? min(max(height, 0), 1) : 1 }
}

/// Over a list, between the bars: first a banner, which stands at the bottom, then the button, if there is one. The banner
/// is as wide as the page, and only where the two would meet does it stay on the free side of the button.
struct BesideButton: Layout {
  let spot: ComposeSpot

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Void) -> CGSize {
    proposal.replacingUnspecifiedDimensions()
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Void) {
    guard let banner = subviews.first else { return }
    let button = subviews.count > 1 ? spot.frame(in: bounds.size) : nil
    let place = Self.banner(beside: button, in: bounds.size) {
      banner.sizeThatFits(ProposedViewSize(width: $0, height: bounds.height)).height
    }
    put(banner, place, in: bounds)
    if let button { put(subviews[1], button, in: bounds) }
  }

  private func put(_ view: LayoutSubview, _ frame: CGRect, in bounds: CGRect) {
    let origin = CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY)
    view.place(at: origin, proposal: ProposedViewSize(frame.size))
  }

  /// `height`: that of the banner at a width.
  static func banner(beside button: CGRect?, in page: CGSize, height: (CGFloat) -> CGFloat) -> CGRect {
    let (margin, gap) = (Space.overlay, Space.wide)
    func frame(from left: CGFloat, to right: CGFloat) -> CGRect {
      let (width, bottom) = (max(right - left, 0), page.height - margin.bottom)
      let high = height(width)
      return CGRect(x: left, y: bottom - high, width: width, height: high)
    }
    let whole = frame(from: margin.leading, to: page.width - margin.trailing)
    guard let button, whole.height > 0, whole.minY < button.maxY + gap else { return whole }
    return button.midX < page.width / 2
      ? frame(from: button.maxX + gap, to: whole.maxX) : frame(from: whole.minX, to: button.minX - gap)
  }
}
