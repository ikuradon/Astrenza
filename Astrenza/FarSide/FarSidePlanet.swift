import SwiftUI

/// The planet of "About Astrenza", and the moon that goes a quarter round it at each tap. At the seventh it goes behind
/// the planet and stays there: that is the way to its far side.
struct FarSidePlanet: View {
  let farSide: FarSide
  let open: () -> Void
  @State private var taps = 0
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  private static let last = 7

  var body: some View {
    Button(action: tap) {
      MoonOnItsWay(turn: Double(taps) / 4)
        .frame(width: MoonOnItsWay.room.width, height: MoonOnItsWay.room.height)
        .contentShape(.rect)
    }
    .buttonStyle(.plain)
    .accessibilityLabel("Planet with a moon")
    .accessibilityValue(place)
    .accessibilityIdentifier("about.planet")
    // Hidden again, it can be found again.
    .onChange(of: farSide.isKnown) { _, isKnown in if !isKnown { taps = 0 } }
  }

  private var place: Text {
    if taps == Self.last { return Text("The moon is on the far side") }
    return switch taps % 4 {
    case 0: Text("The moon is on the left")
    case 1: Text("The moon is in front")
    case 2: Text("The moon is on the right")
    default: Text("The moon is behind the planet")
    }
  }

  private func tap() {
    guard taps < Self.last else { return open() }
    let isLast = taps + 1 == Self.last
    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.35)) {
      taps += 1
    } completion: {
      if isLast { open() }
    }
  }
}

/// `turn`: how far round the moon is, 1 being the whole way, from the left and first before the planet.
private struct MoonOnItsWay: View, Animatable {
  var turn: Double

  nonisolated var animatableData: Double {
    get { turn }
    set { turn = newValue }
  }

  private static let cell: CGFloat = 4
  private static let orbit = PlanetOrbit(width: 62, height: 16, tilt: -16, dots: 24, dot: 2, moon: 8)
  static let room = CGSize(width: 136, height: CGFloat(TurningPlanet.side) * cell + 8)

  var body: some View {
    let moon = Self.orbit.place(CGFloat(turn))
    ZStack {
      Dots(isBehind: true)
      Planet().zIndex(1)
      Dots(isBehind: false).zIndex(2)
      Path(LoadingPlanetView.round(Self.orbit.moon))
        .offsetBy(dx: Self.room.width / 2, dy: Self.room.height / 2)
        .fill(.tint)
        .offset(x: moon.point.x, y: moon.point.y)
        .zIndex(moon.isBehind ? 0 : 3)
    }
    .accessibilityHidden(true)
  }

  private struct Dots: View {
    let isBehind: Bool

    var body: some View {
      let orbit = MoonOnItsWay.orbit
      Path(orbit.path(of: orbit.places(orbit.dots).filter { $0.isBehind == isBehind }))
        .offsetBy(dx: MoonOnItsWay.room.width / 2, dy: MoonOnItsWay.room.height / 2)
        .fill(.tint)
        .opacity(Double(PlanetScene.light))
    }
  }

  private struct Planet: View {
    private static let picture = TurningPlanet.strip?.cropping(
      to: CGRect(x: 0, y: 0, width: TurningPlanet.side, height: TurningPlanet.side))

    var body: some View {
      if let picture = Self.picture {
        Image(decorative: picture, scale: 1).resizable().interpolation(.none)
          .frame(width: CGFloat(TurningPlanet.side) * cell, height: CGFloat(TurningPlanet.side) * cell)
      }
    }
  }
}
