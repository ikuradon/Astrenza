import NostrKit
import SwiftUI

/// The menu button under a post, and around it how many relays took the post while it is being sent (docs/spec.md, "How
/// a post went out"). The only view of a row that follows it, and as large in every state.
struct HomeMenuButton: View {
  let post: EventID
  let writer: AccountWriter?
  let menu: PostMenu?
  let anchor: PostBarAnchor

  var body: some View {
    let delivery = writer?.deliveries.posts[post]
    Button {
      if let menu { anchor.open(PostMenuItem.menu(menu.more)) }
    } label: {
      Group {
        if let delivery {
          // Another post in the same cell is not the same ring.
          RelayRing(delivery: delivery).id(post)
        } else {
          Image(systemName: "ellipsis")
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .contentShape(Rectangle())
    }
    .accessibilityLabel("More")
    .accessibilityValue(delivery.map { Text("\($0.taken) of \($0.relays.count) relays") } ?? Text(verbatim: ""))
    .accessibilityIdentifier("row.action.more")
    .pressMenu(menu, at: .more)
  }
}

/// While a post is sent: a ring that fills as relays take it, with their number. Then a check for a moment, or the dots
/// in as much of a ring as relays took it. Just the dots when all did.
private struct RelayRing: View {
  let delivery: PostDelivery
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  private static let size: CGFloat = 26

  var body: some View {
    let isSmall = delivery.stage == .ended
    ZStack {
      if !isSmall || delivery.share < 1 {
        Circle().stroke(.quaternary, lineWidth: isSmall ? 1 : 2)
        Circle()
          .trim(from: 0, to: delivery.share)
          .stroke(
            isSmall ? AnyShapeStyle(.secondary) : AnyShapeStyle(.tint),
            style: .init(lineWidth: isSmall ? 1 : 2, lineCap: .round)
          )
          .rotationEffect(.degrees(-90))
      }
      switch delivery.stage {
      case .underWay: count
      case .arrived: Image(systemName: "checkmark").font(.system(size: 11, weight: .bold)).foregroundStyle(.tint)
      case .ended: Image(systemName: "ellipsis")
      }
    }
    .frame(width: Self.size, height: Self.size)
    .animation(reduceMotion ? nil : .easeOut(duration: 0.3), value: delivery)
  }

  private var count: some View {
    Text(verbatim: "\(delivery.taken.formatted())/\(delivery.relays.count.formatted())")
      .font(.system(size: 10, weight: .semibold).width(.condensed).monospacedDigit())
      .foregroundStyle(.primary)
      .lineLimit(1)
      .minimumScaleFactor(0.6)
      .frame(width: Self.size - 6)
      .contentTransition(.identity)
  }
}
