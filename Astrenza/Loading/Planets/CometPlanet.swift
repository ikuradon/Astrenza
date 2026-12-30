import CoreGraphics
import Foundation

extension PlanetKind {
  /// The moon is a comet: its way glows behind it and goes out.
  static let comet = PlanetKind(name: "comet", share: 1.0 / 6) { size in
    let (orbit, steps, lap) = (size.orbit, 64, 3.2)
    let tails = (0..<steps).map { step in
      let turn = Double(step) / Double(steps)
      var tail = PlanetGlow(size)
      for age in stride(from: 1.0, to: 0, by: -0.015) {
        let place = orbit.point(CGFloat(comet(at: turn - age * 0.3)))
        tail.put(place.point, 0.1 + 0.75 * pow(1 - age, 1.3), radius: 1.2 - age * 1.5, isBehind: place.isBehind)
      }
      return tail
    }
    return { tint in
      var scene = PlanetScene.today(size)
      scene.trail = PlanetStrip(tails, of: size, in: tint, seconds: lap)
      scene.way = (0..<steps).map { orbit.place(CGFloat(comet(at: Double($0) / Double(steps)))) }
      scene.lap = lap
      scene.light = 0.2
      return scene
    }
  }

  /// Quicker before the planet, as near things are.
  private static func comet(at turn: Double) -> Double { turn + 0.045 * sin(2 * .pi * (turn - 0.02)) }
}
