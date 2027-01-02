import AstrenzaDesign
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
      ButtonKind.sign.feel()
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
  }
}

/// While a post is sent: a ring that fills as relays take it, with how many did, and the moon at its tip, which so goes
/// from relay to relay. Then a check for a moment, or the dots in as much of a ring as relays took it. Just the dots when
/// all did: three moons that fall from the ring.
struct RelayRing: View {
  let delivery: PostDelivery
  /// That of the button. Smaller, a number of two digits still fits in.
  var size: CGFloat = 26
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  /// The moons fall, and are the dots at the end.
  @State private var isLanding = false

  /// The moon at its tip, and those that fall.
  private var hasMoons: Bool { !reduceMotion && FarSide.shared.hasSurprises }

  var body: some View {
    let isSmall = delivery.stage == .ended
    ZStack {
      if !isSmall || delivery.share < 1 {
        Circle().stroke(.quaternary, lineWidth: isSmall ? 1 : 2)
        Circle()
          .trim(from: 0, to: delivery.share)
          .stroke(
            isSmall ? AnyShapeStyle(.textSecondary) : AnyShapeStyle(.tint),
            style: .init(lineWidth: isSmall ? 1 : 2, lineCap: .round)
          )
          .rotationEffect(.degrees(-90))
      }
      if !isSmall, hasMoons {
        MoonShape()
          .fill(.tint)
          .frame(width: 6, height: 6)
          // It goes the last way with the ring and is gone when that is whole.
          .scaleEffect(delivery.stage == .underWay ? 1 : 0)
          .animation(.easeIn(duration: 0.12).delay(0.18), value: delivery.stage)
          .modifier(OnRing(share: delivery.share, radius: size / 2))
      }
      switch delivery.stage {
      case .underWay: count
      case .arrived:
        Image(systemName: "checkmark").font(.system(size: Letters.least, weight: .bold)).foregroundStyle(.tint)
      case .ended: Image(systemName: "ellipsis").opacity(isLanding ? 0 : 1)
      }
    }
    .frame(width: size, height: size)
    .animation(reduceMotion ? nil : .easeOut(duration: 0.3), value: delivery)
    .overlay { if isLanding { Surprise(.moonsLand, counts: .moonsLand) } }
    .onChange(of: delivery.stage) { before, now in
      isLanding = hasMoons && before == .arrived && now == .ended
      guard isLanding else { return }
      Task {
        try? await Task.sleep(for: .seconds(SurpriseDrawing.landing))
        isLanding = false
      }
    }
  }

  private var count: some View {
    // Out of how many says the ring, whose size is the bar's: there is no room for it in letters one can read.
    Text(verbatim: delivery.taken.formatted())
      .font(.system(size: Letters.least, weight: .semibold).monospacedDigit())
      .foregroundStyle(Color.primary)
      .lineLimit(1)
      .fixedSize()
      .contentTransition(.identity)
  }
}

/// Holds a view on the tip of a ring that fills from its top, upright and on whole points.
private struct OnRing: ViewModifier, Animatable {
  var share: Double
  let radius: CGFloat

  nonisolated var animatableData: Double {
    get { share }
    set { share = newValue }
  }

  func body(content: Content) -> some View {
    let angle = (share - 0.25) * 2 * .pi
    content.offset(x: (cos(angle) * radius).rounded(), y: (sin(angle) * radius).rounded())
  }
}

/// The planet's moon (`LoadingPlanetView`).
private struct MoonShape: Shape {
  nonisolated func path(in rect: CGRect) -> Path {
    Path(LoadingPlanetView.round(rect.width)).offsetBy(dx: rect.midX, dy: rect.midY)
  }
}
