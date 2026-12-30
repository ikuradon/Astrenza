import QuartzCore
import UIKit

/// The moments at the buttons under a post, each round the middle of its symbol.
extension SurpriseDrawing {
  /// The heart is the planet, turns and hops, and is the heart again.
  static let heartPlanet = SurpriseDrawing { middle, _ in
    let heart = picture(heartStrip, at: CGPoint(x: 0.5, y: 0.5))
    MovingView.turn(heart, through: ["contentsRect": heartStrip.parts], lasting: heartStrip.seconds)
    MovingView.once(
      heart, "position.y", through: [0, -1, -2, -2, -1, 0].map { $0 + 0.5 }, lasting: 0.3, isStepped: true)
    middle.addSublayer(heart)
  }

  /// The moon goes once round the heart, before it and behind it, and draws its orbit as it goes. The half that
  /// `isBehind` lies in a view of its own under the heart.
  static func heartMoon(isBehind: Bool) -> SurpriseDrawing {
    SurpriseDrawing { middle, look in
      let (seconds, steps, tint) = (SmallMoment.heartMoon.length, 24.0, PlanetTint(look).color.cgColor)
      let orbit = PlanetOrbit(width: 16, height: 6, tilt: -18, dots: 16, dot: 2, moon: 4)
      /// Fast at first; on whole steps.
      func turn(_ time: Double) -> Double { ((1 - pow(1 - time / seconds, 1.7)) * steps).rounded(.down) / steps }
      let dots = CAShapeLayer()
      dots.fillColor = tint
      dots.opacity = 0
      play(dots, "path", lasting: seconds) { time in
        let gone = Int(turn(time) * Double(orbit.dots) + 0.001)
        return orbit.path(of: orbit.places(orbit.dots).prefix(gone + 1).filter { $0.isBehind == isBehind })
      }
      play(dots, "opacity", lasting: seconds) { 0.85 * (1 - $0.part(seconds * 0.72, seconds)) }
      let moon = moon(orbit.moon, tint)
      moon.opacity = 0
      play(moon, "position", lasting: seconds) { orbit.place(turn($0)).point }
      play(moon, "opacity", lasting: seconds) { orbit.place(turn($0)).isBehind == isBehind ? 1 : 0 }
      play(moon, "transform.scale", lasting: seconds) { $0 > seconds * 0.92 ? 0.5 : 1 }
      for layer in [dots, moon] { middle.addSublayer(layer) }
    }
  }

  /// The moon goes half round the arrows from the left, and then away, up to the right, with a tail behind it.
  static let repostMoon = SurpriseDrawing { middle, look in
    let (seconds, tint) = (SmallMoment.repostMoon.length, PlanetTint(look).color.cgColor)
    func place(_ way: Double) -> CGPoint {
      if way < 0.55 {
        let angle = Double.pi * (1 + way / 0.55)
        return CGPoint(x: (cos(angle) * 13).rounded(), y: (sin(angle) * -10.5).rounded())
      }
      let part = (way - 0.55) / 0.45
      return CGPoint(x: (13 + sin(part * 1.4) * 7).rounded(), y: (-16 * part).rounded())
    }
    for behind in (0..<6).reversed() {
      let part = moon(4, tint)
      if behind > 0 { part.path = CGPath(rect: behind < 3 ? wideTail : thinTail, transform: nil) }
      part.opacity = 0
      /// How far this part is; the tail is a little behind.
      func way(_ time: Double) -> Double { time / 0.5 - Double(behind) * 0.05 }
      play(part, "position", lasting: seconds) { place(way($0).unit) }
      play(part, "opacity", lasting: seconds) { time in
        guard 0...1 ~= way(time) else { return 0.0 }
        return (1 - Double(behind) / 6) * (1 - way(time).part(0.8, 1) * 0.7)
      }
      middle.addSublayer(part)
    }
  }

  private static let wideTail = CGRect(x: -1, y: -1, width: 2, height: 2)
  private static let thinTail = CGRect(x: 0, y: 0, width: 1, height: 1)

  /// How long three moons take to land.
  static let landing = 0.3

  /// Every relay took the post: three moons fall from the ring, hop once, and are the dots of "…".
  static let moonsLand = SurpriseDrawing { middle, look in
    let (tint, ink) = (PlanetTint(look).color.cgColor, UIColor.secondaryLabel.resolvedColor(with: look).cgColor)
    for index in 0..<3 {
      // What it is in the end, and stays until the symbol takes its place.
      let dot = moon(3, ink, at: CGPoint(x: Double(index - 1) * 5.4, y: 0))
      let (falling, landed) = (LoadingPlanetView.round(3), CGPath(ellipseIn: dotBox, transform: nil))
      dot.path = landed
      func part(_ time: Double) -> Double { (time - Double(index) * 0.05) / 0.2 }
      play(dot, "opacity", lasting: landing) { part($0) < 0 ? 0 : 1 }
      play(dot, "path", lasting: landing) { part($0) < 1 ? falling : landed }
      play(dot, "fillColor", lasting: landing) { part($0) < 1 ? tint : ink }
      play(dot, "position.y", lasting: landing) { time in
        let part = part(time)
        if part >= 1 { return 0.0 }
        return part < 0.62 ? -13 + 13 * pow(part.unit / 0.62, 2) : -3 * sin((part - 0.62) / 0.38 * .pi)
      }
      middle.addSublayer(dot)
    }
  }

  /// A dot of "…", as large and as far from the next as the symbol's, which takes its place.
  private static let dotBox = CGRect(x: -1.4, y: -1.4, width: 2.8, height: 2.8)

  /// The planet's faces in the shape of a heart.
  private static let heartStrip: PlanetStrip = {
    let rows = [
      "...###.....###...", ".######...######.", ".#######.#######.", "#################", "#################",
      "#################", "#################", ".###############.", ".###############.", "..#############..",
      "...###########...", "....#########....", "......#####......", ".......###.......", "........#........",
    ]
    return PlanetStrip(
      columns: rows[0].count, rows: rows.count, cell: 1, steps: TurningPlanet.faces,
      seconds: Double(TurningPlanet.faces) * 0.032
    ) { face, cells in
      for (line, row) in rows.enumerated() {
        for (column, sign) in row.enumerated() where sign == "#" {
          let ground = TurningPlanet.ground(line + 1, column, face: face)
          let isShaded = Double(column) + Double(line) * 1.55 > 24.5
          cells.set(column, line, LaunchColor(isShaded ? ground.shade : ground.color))
        }
      }
    }
  }()
}
