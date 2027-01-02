import CoreGraphics
import Foundation

extension PlanetKind {
  /// The rare guest: the moon has the leading part, with its hare, and the planet goes round it.
  static let hare = PlanetKind(name: "hare", share: 1.0 / 30) { size in
    let (steps, lap) = (32, 3.0)
    let (way, dots) = MoonHare.orbit(size)
    let planet = PlanetStrip(columns: 5, rows: 5, cell: size.cell, steps: 10, seconds: 2) { step, cells in
      LittlePlanet.draw(turned: step, in: &cells)
    }
    return { tint in
      let moon = PlanetStrip(
        columns: TurningPlanet.side, rows: TurningPlanet.side, cell: size.cell, steps: steps, seconds: lap
      ) { step, cells in
        MoonHare(tint).draw(step, of: steps, in: &cells)
      }
      return PlanetScene(ball: moon, guest: planet, way: way.places(steps), lap: lap, dots: dots)
    }
  }
}

/// The app's planet as small as a moon.
enum LittlePlanet {
  private static let ground = Array("bsscbbsscb").compactMap(TurningPlanet.Ground.init)

  static func draw(turned step: Int, in cells: inout LaunchCells) {
    for (row, wide) in [3, 5, 5, 5, 3].enumerated() {
      let shaded = [0, 0, 1, 3, 3][row]
      for index in 0..<wide {
        let column = (5 - wide) / 2 + index
        let ground = ground[((column - row - step) % 10 + 10) % 10]
        cells.set(column, row, LaunchColor(index >= wide - shaded ? ground.shade : ground.color))
      }
    }
  }
}

/// The hare in the moon.
struct MoonHare {
  /// The colours of the moon's ground, the hare, its eyes and the craters, in the light and in the shade.
  private let tones: [[LaunchColor]]

  init(_ tint: PlanetTint) {
    switch tint {
    case .accent(_, let isDark): self.init(tint.color, isDark: isDark)
    case .picture:
      self.init([[0xFFFFFF, 0xA79FD6, 0x38327F, 0xDDDAEB], [0xD5D1E4, 0x8B83BE, 0x2A2566, 0xBDB8D2]])
    }
  }

  init(_ ground: LaunchColor, isDark: Bool) {
    let parts =
      isDark
      ? [[0, 1, -0.64, -0.2], [-0.22, 0.59, -0.64, -0.38]] : [[0, 0.9, -0.44, 0.24], [-0.27, 0.66, -0.44, -0.08]]
    tones = parts.map { $0.map(ground.mixed) }
  }

  private init(_ tones: [[UInt32]]) { self.tones = tones.map { $0.map(LaunchColor.init) } }

  private static let shape = [
    "..#..#..", "..#..#..", "..#..#..", "..####..", ".######.", ".#o##o#.", ".######.", "..####..",
  ]
  .map(Array.init)
  /// The moon always shows the same side, as ours does.
  private static let craters = [(3, 5, 1.1), (13, 4, 1.5), (14, 10, 1.1), (3, 12, 1.5), (10, 14, 1.2)]

  /// How far the hare is from the middle: on the planet's side.
  private static func place(_ step: Int, of steps: Int) -> Int {
    2 * Int((-1.9 * cos(Double(step) / Double(steps) * 2 * .pi)).rounded(.down)) + 1
  }

  /// What the hare has at a cell of the moon: nil beside it.
  private static func hare(_ column: Int, _ line: Int, at step: Int, of steps: Int) -> Int? {
    let place = place(step, of: steps)
    // In the air whenever it moves.
    let up = [step - 1, step + 1].contains { self.place($0, of: steps) != place } ? 1 : 0
    let (across, down) = (column - 4 - place, line - 5 + up)
    guard shape.indices.contains(down), shape[down].indices.contains(across) else { return nil }
    switch shape[down][across] {
    case "#": return 1
    case "o": return 2
    default: return nil
    }
  }

  /// A cell of the moon while the planet is at `step` of `steps` on its way round.
  func color(_ column: Int, _ line: Int, isShaded: Bool, at step: Int, of steps: Int) -> LaunchColor {
    let isCrater = Self.craters.contains { hypot(Double(column - $0.0), Double(line - $0.1)) <= $0.2 }
    let tone = Self.hare(column, line, at: step, of: steps) ?? (isCrater ? 3 : 0)
    return tones[isShaded ? 1 : 0][tone]
  }

  func draw(_ step: Int, of steps: Int, in cells: inout LaunchCells) {
    for (line, row) in TurningPlanet.rows.enumerated() {
      for index in row.cells.indices {
        let (column, isShaded) = (
          (TurningPlanet.side - row.cells.count) / 2 + index, index >= row.cells.count - row.shaded
        )
        cells.set(column, line, color(column, line, isShaded: isShaded, at: step, of: steps))
      }
    }
  }

  /// The way of a planet round the moon, a little inside the moon's round the planet, and its dots.
  static func orbit(_ size: LoadingPlanet.Size) -> (way: PlanetOrbit, dots: [PlanetScene.Place]) {
    let own = size.orbit
    let way = PlanetOrbit(
      width: own.width - own.dot, height: own.height * 0.8, tilt: own.tilt, dots: own.dots, dot: own.dot,
      moon: own.moon)
    return (way, way.dots(besides: size, isFree: true))
  }
}
