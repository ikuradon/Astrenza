import CoreGraphics
import Foundation
import QuartzCore

extension SkyMoon {
  private static let craters = [(3.0, 5.0, 1.1), (13, 4, 1.5), (14, 10, 1.1), (3, 12, 1.5), (10, 14, 1.2), (7, 7, 1.6)]

  /// The moon in the planet's cells, `angle` degrees from the sun: lit from the right while it grows. `hare`: the full
  /// moon shows its hare (`MoonHare`) where it is lit, at that step of the planet's 32 round it.
  static func draw(
    _ angle: Double, isMirrored: Bool, in colors: LaunchColors, hare: Int? = nil, to cells: inout LaunchCells
  ) {
    // Lit and dark, each with its craters.
    let tones = (colors.isDark ? [0.59, 0, -0.74, -0.67] : [0.67, 0.39, -0.44, -0.27]).map(colors.tint.mixed)
    let edge = cos(angle * .pi / 180)
    for (line, row) in TurningPlanet.rows.enumerated() {
      let wide = row.cells.count
      for index in 0..<wide {
        let place = (Double(index) + 0.5) / Double(wide) * 2 - 1
        let side = isMirrored ? -place : place
        let isLit = angle <= 180 ? side > edge : side < -edge
        let column = (TurningPlanet.side - wide) / 2 + index
        if isLit, let hare {
          let isShaded = index >= wide - row.shaded
          let color = MoonHare(colors.tint, isDark: colors.isDark).color(
            column, line, isShaded: isShaded, at: hare, of: 32)
          cells.set(column, line, color)
          continue
        }
        let isCrater = craters.contains { hypot(Double(column) - $0.0, Double(line) - $0.1) <= $0.2 }
        cells.set(column, line, tones[(isLit ? 0 : 2) + (isCrater ? 1 : 0)])
      }
    }
  }
}

extension LaunchStage {
  /// Small stars around, never under the planet.
  func stars(_ alpha: (Double) -> Double) -> CALayer {
    let sky = CALayer()
    let places = [(60, 209), (328, 173), (297, 599), (81, 569), (208, 135), (345, 429), (39, 391)]
    for (index, place) in places.enumerated() {
      let star = dot(4, colors.tint)
      star.position = CGPoint(x: place.0, y: place.1)
      fade(star, .all) { alpha($0) * (0.25 + 0.3 * (0.5 + 0.5 * sin($0 * 2.4 + Double(index) * 2))) }
      sky.addSublayer(star)
    }
    return sky
  }
}

/// Planet and moon change places: the moon as it is tonight, with its name. A full one has its hare.
@MainActor
struct TonightJoke: LaunchDrawing {
  private let stage: LaunchStage

  init(_ stage: LaunchStage, moon: SkyMoon) {
    self.stage = stage
    let (all, scene) = (LaunchStage.Stretch.all, stage.scene)
    scene.addSublayer(stage.stars { $0.part(0.1, 0.4) })
    let half = LaunchPlace.planet / 2
    let turn = { (time: Double) in (0.62 + LaunchOrbit.lap(max(time - 0.36, 0))).wrapped(1) }
    // It hops after the planet.
    let hare = { (time: Double) in moon.name == .full ? Int(turn(time) * 32) : nil }
    let disc = stage.film(
      columns: TurningPlanet.side, rows: TurningPlanet.side,
      at: CGPoint(x: LaunchPlace.x - half, y: LaunchPlace.y - half), all,
      key: { Int((min($0, 0.65) * 60).rounded()) * 32 + (hare($0) ?? 0) },
      draw: { time, cells in
        SkyMoon.draw(
          moon.angle * time.part(0.1, 0.62).soft, isMirrored: moon.isMirrored, in: stage.colors,
          hare: hare(time), to: &cells)
      })
    disc.zPosition = LaunchSystem.Depth.body
    stage.fade(disc, all) { $0.part(0, 0.14) }
    scene.addSublayer(disc)

    let system = LaunchSystem(stage, in: scene)
    system.light(all) { time, _ in 0.45 * time.part(0.3, 0.5) }
    system.moon.isHidden = true
    let planet = Self.littlePlanet(stage)
    stage.show(planet, all) { $0 >= 0.36 }
    stage.size(planet, all) { $0 < 0.42 ? 4 / 6 : 1 }
    stage.move(planet, all, stepped: true) { system.orbit.place(turn($0)).point }
    stage.play(planet, "zPosition", all, stepped: true) {
      LaunchSystem.Depth.moon(isBehind: system.orbit.place(turn($0)).isBehind)
    }
    scene.addSublayer(planet)

    let block = LaunchPlace.y + 108
    let age = moon.age.formatted(.number.precision(.fractionLength(1)))
    for text in [
      stage.text(
        moon.name.words, 19, isBold: true, stage.colors.ink, at: LaunchLine(baseline: LaunchPlace.y + 126, block: block)
      ),
      stage.text(String(localized: "\(age) days old"), 15, at: LaunchLine(baseline: LaunchPlace.y + 152, block: block)),
    ] {
      stage.fade(text, all) { $0.part(0.52, 0.64) }
      stage.words.addSublayer(text)
    }
  }

  /// The app's planet as small as a moon, turning.
  private static func littlePlanet(_ stage: LaunchStage) -> CALayer {
    stage.film(
      columns: 5, rows: 5, cell: CGSize(width: 6, height: 6), at: .zero, .all, key: { Int($0 * 5) },
      draw: { LittlePlanet.draw(turned: Int($0 * 5), in: &$1) })
  }

  var waiting: LaunchLine { LaunchLine(baseline: LaunchPlace.y + 188, block: LaunchPlace.y + 108) }

  /// The screen wanes from the right, as a moon does.
  func leave(_ stretch: LaunchStage.Stretch) {
    let radius = stage.reach * 1.03
    stage.open(stage.root, stretch) { part in
      let edge = cos((214 + 146 * (part * 0.7 + part * part * 0.3)) * .pi / 180)
      return { cell in
        let half = max(radius * radius - pow(cell.y - LaunchPlace.y, 2), 0).squareRoot()
        return cell.x > LaunchPlace.x - half * edge
      }
    }
  }
}
