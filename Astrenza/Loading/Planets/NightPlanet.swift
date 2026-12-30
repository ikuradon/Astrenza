import CoreGraphics
import Foundation

extension PlanetKind {
  /// The moon is a lamp: day and night go round the planet with it, and at night its towns are lit.
  static let night = PlanetKind(name: "night", share: 1.0 / 6) { size in
    let (steps, lap) = (44, 4.4)
    let days = PlanetStrip(
      columns: TurningPlanet.side, rows: TurningPlanet.side, cell: size.cell, steps: steps, seconds: lap
    ) { step, cells in
      let angle = Double.pi - Double(step) / Double(steps) * 2 * .pi
      let lamp = (x: cos(angle) * 0.95, y: -0.34, z: sin(angle) * 0.9)
      for (line, row) in TurningPlanet.rows.enumerated() {
        for (index, ground) in row.cells.enumerated() {
          let column = (TurningPlanet.side - row.cells.count) / 2 + index
          let (x, y) = (Double(column - 8) / 8.6, Double(line - 8) / 8.6)
          let light = x * lamp.x + y * lamp.y + max(1 - x * x - y * y, 0).squareRoot() * lamp.z
          let isTown = light < -0.1 && towns.contains { $0 == (column, line) }
          cells.set(column, line, isTown ? .cloud : LaunchColor(light > 0 ? ground.color : ground.shade))
        }
      }
    }
    return { _ in
      var scene = PlanetScene.today(size)
      (scene.ball, scene.lap) = (days, lap)
      scene.way = size.orbit.places(steps)
      return scene
    }
  }

  private static let towns = [
    (8, 2), (9, 2), (3, 5), (14, 6), (2, 9), (4, 11), (5, 11), (8, 12), (12, 10), (13, 10), (6, 14), (11, 13),
  ]
}
