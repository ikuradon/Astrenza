import CoreGraphics
import Foundation

/// The curves the drawings of a start move by.
extension Double {
  /// How far this moment is between two others, 0 to 1; `end` may lie before `start`.
  func part(_ start: Double, _ end: Double) -> Double { ((self - start) / (end - start)).unit }

  /// Not under 0 and not over 1.
  var unit: Double { Swift.min(Swift.max(self, 0), 1) }

  /// Slow at both ends.
  var soft: Double {
    let part = unit
    return part * part * (3 - 2 * part)
  }

  /// Fast at first, slow at the end.
  var out: Double { 1 - pow(1 - unit, 3) }

  /// The value this part of the way from one to the other.
  func mix(_ from: Double, _ to: Double) -> Double { from + (to - from) * self }

  /// On a grid.
  func snapped(_ step: Double) -> Double { (self / step + 0.5).rounded(.down) * step }

  /// The rest that is never negative.
  func wrapped(_ length: Double) -> Double {
    let rest = truncatingRemainder(dividingBy: length)
    return rest < 0 ? rest + length : rest
  }
}

/// Where things stand in the drawings of a start: in points around the planet, as on a screen 390 points wide and 844
/// high. `LaunchStage` puts them in the middle of the screen there is.
enum LaunchPlace {
  static let x = 195.0
  static let y = 396.0
  static let middle = CGPoint(x: x, y: y)
  /// The top of the name.
  static let name = y + 100
  /// The width of the planet's cells.
  static let cell = 8.0
  static let planet = Double(TurningPlanet.side) * cell
}

/// The way of a moon round the planet, a tilted ellipse, half of it behind the planet.
struct LaunchOrbit: Equatable {
  var width = 122.0
  var height = 30.0
  /// In radians.
  var tilt = -16 * Double.pi / 180

  static let dots = 28
  /// The width of its moon.
  static let moon = 12.0

  struct Place: Equatable {
    var x: Double
    var y: Double
    let isBehind: Bool

    /// On whole points, as everything in a drawing of cells.
    var rounded: Place { Place(x: x.snapped(1), y: y.snapped(1), isBehind: isBehind) }
    /// On the page.
    var point: CGPoint { CGPoint(x: LaunchPlace.x + x, y: LaunchPlace.y + y) }
  }

  /// `turn`: 0 to 1 is once round, from the left, first before the planet. From the planet's middle.
  func way(_ turn: Double) -> Place {
    let angle = Double.pi - turn * 2 * Double.pi
    let (across, down) = (width * cos(angle), height * sin(angle))
    return Place(
      x: across * cos(tilt) - down * sin(tilt), y: across * sin(tilt) + down * cos(tilt), isBehind: sin(angle) < -0.001)
  }

  func place(_ turn: Double) -> Place { way(turn).rounded }

  /// Where the moon is after `seconds`, in steps, as while something loads.
  static func lap(_ seconds: Double, from start: Double = 0) -> Double {
    ((start + seconds / 3).wrapped(1) * 32 + 1e-6).rounded(.down) / 32
  }
}

/// Accidents that are the same ones every time.
enum LaunchGrain {
  /// 0 to 1 for a cell: which of its neighbours goes first where a drawing comes or goes in cells.
  static func coarse(_ x: Int, _ y: Int) -> Double { small[y & 3][x & 3] }

  /// The same, finer.
  static func fine(_ x: Double, _ y: Double) -> Double {
    large[Int(y.rounded(.down)) & 7][Int(x.rounded(.down)) & 7]
  }

  private static let small = [[1, 9, 3, 11], [13, 5, 15, 7], [4, 12, 2, 10], [16, 8, 14, 6]].map { row in
    row.map { (Double($0) - 0.5) / 16 }
  }

  /// Ordered dithering, eight by eight.
  private static let large: [[Double]] = {
    var grid = [[0]]
    for _ in 0..<3 {
      let side = grid.count
      grid = (0..<(side * 2)).map { row in
        (0..<(side * 2)).map { column in
          let quarter = [[0, 2], [3, 1]][row < side ? 0 : 1][column < side ? 0 : 1]
          return grid[row % side][column % side] * 4 + quarter
        }
      }
    }
    return grid.map { row in row.map { (Double($0) + 0.5) / 64 } }
  }()

  /// 0 to 1 for up to three numbers.
  static func hash(_ x: Double, _ y: Double = 0, _ other: Double = 0) -> Double {
    func bits(_ number: Double) -> UInt32 { UInt32(bitPattern: Int32(truncatingIfNeeded: Int(number))) }
    var number = bits(x) &* 374_761_393 ^ bits(y) &* 668_265_263 ^ bits(other) &* 715_827_882
    number = (number ^ number >> 13) &* 1_274_126_177
    return Double(number ^ number >> 16) / 4_294_967_296
  }

  /// `hash`, without steps between whole numbers.
  static func rough(_ x: Double, _ y: Double) -> Double {
    let (column, row) = (x.rounded(.down), y.rounded(.down))
    let (across, down) = ((x - column).soft, (y - row).soft)
    return down.mix(
      across.mix(hash(column, row), hash(column + 1, row)),
      across.mix(hash(column, row + 1), hash(column + 1, row + 1)))
  }
}
