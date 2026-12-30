import CoreGraphics
import Foundation

extension PlanetKind {
  /// The icon's ring, whole. The moon sits on it and weighs it down wherever it is.
  static let ring = PlanetKind(name: "ring", share: 1.0 / 6) { size in
    let (steps, lap) = (48, 3.0)
    let ring = Ring(size)
    let moons = (0..<steps).map { ring.place(.pi - Double($0) / Double(steps) * 2 * .pi, moon: $0, of: steps) }
    let rings = moons.enumerated().map { step, moon in
      var glow = PlanetGlow(size)
      for degree in 0..<360 {
        let place = ring.place(Double(degree) / 180 * .pi, moon: step, of: steps)
        // A gap on both sides of the moon, or it would be lost in the ring.
        let apart = hypot(place.point.x - moon.point.x, place.point.y - moon.point.y)
        guard apart >= size.orbit.moon / 2 + size.orbit.dot else { continue }
        glow.put(place.point, place.isBehind ? 0.4 : 0.85, isBehind: place.isBehind)
        guard size != .small else { continue }
        let below = CGPoint(x: place.point.x, y: place.point.y + size.orbit.dot)
        glow.put(below, place.isBehind ? 0.22 : 0.45, isBehind: place.isBehind)
      }
      return glow
    }
    return { tint in
      var scene = PlanetScene.today(size)
      scene.trail = PlanetStrip(rings, of: size, in: tint, seconds: lap)
      scene.way = moons.map { (CGPoint(x: $0.point.x.rounded(), y: $0.point.y.rounded()), $0.isBehind) }
      scene.lap = lap
      scene.isRing = true
      return scene
    }
  }

  private struct Ring {
    private let width: Double

    init(_ size: LoadingPlanet.Size) {
      width =
        switch size {
        case .small: 15
        case .picture: 24
        case .regular: 37
        case .large: 112
        }
    }

    /// The place at `angle` while the moon is at its `step`.
    func place(_ angle: Double, moon step: Int, of steps: Int) -> PlanetScene.Place {
      let (tilt, moon) = (-10 * Double.pi / 180, Double.pi - Double(step) / Double(steps) * 2 * .pi)
      let across = width * cos(angle)
      let down = width * (0.225 * sin(angle) + 0.12 * cos(angle - moon))
      return (
        CGPoint(x: across * cos(tilt) - down * sin(tilt), y: across * sin(tilt) + down * cos(tilt)), sin(angle) < -0.001
      )
    }
  }
}
